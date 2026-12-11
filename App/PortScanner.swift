import Foundation
import Darwin

/// 车辆（仪表）端口探测器。
///
/// 用途：在车上按一下即可枚举仪表 Wi-Fi 侧开放的 TCP 端口（ADB / Telnet / HTTP 等调试入口），
/// 全部结果走 App 日志（实时上传），便于远程判断是否有可利用的入口。
final class PortScanner {
    static let shared = PortScanner()

    private let queue = DispatchQueue(label: "cw.portscanner", qos: .userInitiated)
    private let stateLock = NSLock()
    private var running = false

    /// 进度回调（主线程）：已扫描数 / 总数 / 已发现端口
    var onProgress: ((Int, Int, [Int]) -> Void)?
    /// 完成回调（主线程）：摘要文字 / 全部结果
    var onFinish: ((String, [Finding]) -> Void)?

    private var cancelled = false
    private var foundPortList: [Int] = []

    func cancel() {
        stateLock.lock()
        cancelled = true
        stateLock.unlock()
    }

    struct Finding {
        let port: Int
        let latencyMs: Int
        let banner: String?
    }

    func start(host: String, log: @escaping (String) -> Void) {
        stateLock.lock()
        let busy = running
        if !busy { running = true }
        stateLock.unlock()
        guard !busy else {
            log("端口扫描：已有任务在运行，忽略本次请求")
            return
        }
        queue.async { [weak self] in
            self?.run(host: host, log: log)
            self?.stateLock.lock()
            self?.running = false
            self?.stateLock.unlock()
        }
    }

    private func run(host: String, log: @escaping (String) -> Void) {
        // 扫描在后台线程跑；回调可能直接改 UI（日志框、浮层），必须切回主线程。
        let emit: (String) -> Void = { text in
            if Thread.isMainThread { log(text) } else { DispatchQueue.main.async { log(text) } }
        }
        let started = Date()
        emit("端口扫描：开始 · 目标 \(host) · 范围 1-65535 · 并发 120 · 超时 400ms")
        var findings: [Finding] = []
        let findingsLock = NSLock()
        var scanned = 0
        let total = 65535
        let group = DispatchGroup()
        let sem = DispatchSemaphore(value: 120)

        for port in 1...65535 {
            stateLock.lock()
            let stop = cancelled
            stateLock.unlock()
            if stop { break }
            sem.wait()
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                defer {
                    group.leave()
                    sem.signal()
                }
                let result = Self.probe(host: host, port: port, timeoutMs: 400)
                findingsLock.lock()
                scanned += 1
                let progress = scanned
                if let result { findings.append(result) }
                findingsLock.unlock()

                if let result {
                    let service = Self.serviceName(result.port)
                    let detail = result.banner.map { " · \($0)" } ?? ""
                    emit("端口扫描：开放 \(result.port) \(service) · \(result.latencyMs)ms\(detail)")
                }
                if progress % 200 == 0 || result != nil {
                    findingsLock.lock()
                    let snapshot = findings.map(\.port).sorted()
                    findingsLock.unlock()
                    DispatchQueue.main.async { [weak self] in
                        self?.onProgress?(progress, total, snapshot)
                    }
                }
                if progress % 5000 == 0 {
                    findingsLock.lock()
                    let count = findings.count
                    findingsLock.unlock()
                    emit("端口扫描：进度 \(progress)/65535 · 已发现 \(count) 个")
                }
            }
        }

        group.wait()
        let elapsed = String(format: "%.1f", Date().timeIntervalSince(started))
        if findings.isEmpty {
            let summary = "未发现开放端口 · \(elapsed)s"
            emit("端口扫描：完成 · \(elapsed)s · 未发现开放端口")
            DispatchQueue.main.async { [weak self] in self?.onFinish?(summary, []) }
            return
        }
        let list = findings
            .sorted { $0.port < $1.port }
            .map { "\($0.port)(\(Self.serviceName($0.port)))" }
            .joined(separator: ", ")
        emit("端口扫描：完成 · \(elapsed)s · 共 \(findings.count) 个开放端口：\(list)")
        let summary = "共 \(findings.count) 个开放端口 · \(elapsed)s"
        let sorted = findings.sorted { $0.port < $1.port }
        DispatchQueue.main.async { [weak self] in self?.onFinish?(summary, sorted) }
    }

    // MARK: - Probe

    static func probe(host: String, port: Int, timeoutMs: Int32) -> Finding? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = 0
        var resolved: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &resolved) == 0, let info = resolved else {
            return nil
        }
        defer { freeaddrinfo(info) }

        let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        let originalFlags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, originalFlags | O_NONBLOCK)

        let start = Date()
        let rc = connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
        if rc != 0 {
            guard errno == EINPROGRESS else { return nil }
            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&descriptor, 1, timeoutMs)
            guard ready > 0 else { return nil }
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else {
                return nil
            }
        }
        let latency = Int(Date().timeIntervalSince(start) * 1000)

        _ = fcntl(fd, F_SETFL, originalFlags)
        var timeout = timeval(tv_sec: 0, tv_usec: 600_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        // HTTP 类端口先发一个请求，才能拿到 Banner。
        if [80, 8000, 8080, 8081, 8443, 8888, 9000].contains(port) {
            let request = "HEAD / HTTP/1.0\r\nHost: \(host)\r\nUser-Agent: CarWithin\r\n\r\n"
            _ = request.withCString { send(fd, $0, strlen($0), 0) }
        }

        return Finding(port: port, latencyMs: latency, banner: readBanner(fd: fd))
    }

    private static func readBanner(fd: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 256)
        let received = buffer.withUnsafeMutableBytes { pointer -> Int in
            guard let base = pointer.baseAddress else { return 0 }
            return recv(fd, base, pointer.count, 0)
        }
        guard received > 0 else { return nil }
        let data = Data(buffer[0..<received])
        if let text = String(data: data, encoding: .utf8) {
            let flattened = text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " | ")
            if !flattened.isEmpty { return String(flattened.prefix(120)) }
        }
        return "hex=" + data.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Service names

    static func serviceName(_ port: Int) -> String {
        switch port {
        case 21: return "FTP"
        case 22: return "SSH"
        case 23: return "Telnet"
        case 25: return "SMTP"
        case 53: return "DNS"
        case 80: return "HTTP"
        case 111: return "rpcbind"
        case 443: return "HTTPS"
        case 554: return "RTSP"
        case 1883: return "MQTT"
        case 2049: return "NFS"
        case 2375: return "Docker"
        case 3000: return "Node/HTTP"
        case 3306: return "MySQL"
        case 5000: return "HTTP-alt"
        case 5555: return "ADB"
        case 5900: return "VNC"
        case 6379: return "Redis"
        case 7000: return "HTTP-alt"
        case 8000: return "HTTP-alt"
        case 8080: return "HTTP-alt"
        case 8081: return "HTTP-alt"
        case 8443: return "HTTPS-alt"
        case 8888: return "HTTP-alt"
        case 9000: return "HTTP-alt"
        case 9090: return "WebSocket"
        case 10000: return "Webmin"
        case 10922: return "极核控制"
        case 10710: return "极核视频"
        case 10711: return "极核辅助"
        case 10930: return "极核公告"
        default: return ""
        }
    }
}
