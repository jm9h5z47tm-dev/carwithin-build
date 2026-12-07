import Foundation

/// 小哈接口把数值都序列化成字符串（`"65.86"`、`"3.296/V"`），宽容解析。
private func hbNumber(_ value: Any?) -> Double? {
    switch value {
    case let value as Double: return value
    case let value as Int: return Double(value)
    case let value as NSNumber: return value.doubleValue
    case let value as String:
        let head = value.components(separatedBy: "/").first ?? value
        return Double(head.trimmingCharacters(in: .whitespaces))
    default: return nil
    }
}
import CommonCrypto
import CryptoKit
import Security

// MARK: - Session

/// Login state for the Hellobike (小哈换电) cloud battery service.
/// The session is device-local: token/ticket never leave this phone.
final class HellobikeBatterySession: Codable {
    var phone: String
    var token: String
    var ticket: String
    var ssid: String
    var savedAt: TimeInterval

    init(phone: String, token: String, ticket: String, ssid: String, savedAt: TimeInterval = Date().timeIntervalSince1970) {
        self.phone = phone
        self.token = token
        self.ticket = ticket
        self.ssid = ssid
        self.savedAt = savedAt
    }

    var maskedPhone: String {
        guard phone.count == 11 else { return phone }
        return phone.prefix(3) + "****" + phone.suffix(4)
    }
}

enum HellobikeBatterySessionStore {
    private static let service = "CarWithin.HellobikeBattery"
    private static let account = "session"
    /// 重新簽名安裝（Sideloadly 每次換簽名身分）後 Keychain 存取組會失效，
    /// 用 UserDefaults 鏡像做回退，避免每次裝新包都要重新登錄。
    private static let mirrorKey = "hellobikeSessionMirror"

    enum Source: String { case keychain, mirror }

    static func load() -> HellobikeBatterySession? { loadWithSource().0 }

    /// 回传会话与来源，顺带把 Keychain 里的会话回填到 UserDefaults 镜像，
    /// 这样锁屏（Keychain 不可读）时仍有镜像可用。
    static func loadWithSource() -> (HellobikeBatterySession?, Source?) {
        if let session = keychainLoad() {
            backfillMirror(session)
            return (session, .keychain)
        }
        if let data = UserDefaults.standard.data(forKey: mirrorKey),
           let session = try? JSONDecoder().decode(HellobikeBatterySession.self, from: data) {
            save(session)
            return (session, .mirror)
        }
        return (nil, nil)
    }

    private static func backfillMirror(_ session: HellobikeBatterySession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        if UserDefaults.standard.data(forKey: mirrorKey) != data {
            UserDefaults.standard.set(data, forKey: mirrorKey)
        }
    }

    /// Keychain 存在但当前不可读（典型场景：锁屏 + 条目是 WhenUnlocked 级）。
    static func keychainUnreadable() -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnAttributes as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecInteractionNotAllowed
    }

    private static func keychainLoad() -> HellobikeBatterySession? {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let session = try? JSONDecoder().decode(HellobikeBatterySession.self, from: data) else { return nil }
        query[kSecReturnData as String] = nil
        return session
    }

    static func save(_ session: HellobikeBatterySession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        deleteKeychainOnly()
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                    kSecValueData as String: data]
        SecItemAdd(query as CFDictionary, nil)
        UserDefaults.standard.set(data, forKey: mirrorKey)
    }

    static func delete() {
        deleteKeychainOnly()
        UserDefaults.standard.removeObject(forKey: mirrorKey)
    }

    private static func deleteKeychainOnly() {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Model

struct HellobikeBatterySnapshot {
    var batteryNo: String
    var batteryType: String
    var stateOfCharge: Int
    var voltage: Double
    var current: Double
    var cellVoltages: [Double]
    var temperatures: [Double]
    var environmentTemperature: Double?
    var mosTemperature: Double?
    var reportTime: Date
    var deadline: Date?
    var fetchedAt: Date

    var cellDelta: Double? {
        guard let low = cellVoltages.min(), let high = cellVoltages.max() else { return nil }
        return high - low
    }

    var tailNumber: String { batteryNo.count >= 4 ? String(batteryNo.suffix(4)) : batteryNo }

    var summaryText: String {
        String(format: CWL("小哈 %d%% · %.1f V · %@ · %@"),
               stateOfCharge, voltage, tailNumber, Self.timeFormatter.string(from: reportTime))
    }

    /// Map the cloud snapshot onto the BMS card model so the existing renderer can draw it.
    func reading() -> ANTBMSReading {
        var available: Set<String> = ["voltage", "current", "power", "charge", "state"]
        if !cellVoltages.isEmpty { available.insert("cellDelta") }
        if !temperatures.isEmpty { available.insert("temperature") }
        if mosTemperature != nil { available.insert("mosTemperature") }
        if deadline != nil { available.insert("deadline") }
        var extra: [String: String] = [:]
        if !batteryType.isEmpty { extra["型号"] = batteryType }
        extra["电池"] = batteryNo
        extra["上报"] = Self.timeFormatter.string(from: reportTime)
        if let deadline { extra["到期"] = Self.dateFormatter.string(from: deadline) }
        if let delta = cellDelta { extra["压差"] = String(format: "%.0f mV", delta * 1000) }
        var reading = ANTBMSReading(voltage: voltage, current: current,
                             power: Int((voltage * current).rounded()),
                             stateOfCharge: stateOfCharge, stateOfHealth: nil,
                             stateCode: current > 0.3 ? 4 : (current < -0.3 ? 2 : 1),
                             capacityAh: 0, remainingAh: 0,
                             cells: cellVoltages.map { Optional($0) },
                             temperatures: temperatures.map { Optional($0) },
                             mosTemperature: mosTemperature,
                             protectionBits: 0, warningBits: 0,
                             available: available, reportedCellDelta: cellDelta,
                             extraDetails: extra)
        reading.family = .hellobikeCloud
        return reading
    }

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()
    static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "MM-dd"; return f
    }()
}

// MARK: - Client

enum HellobikeBatteryError: LocalizedError {
    case network(String)
    case server(code: Int, message: String)
    case tokenExpired
    case decoding(String)
    case notLoggedIn
    case sessionLocked

    var errorDescription: String? {
        switch self {
        case .network(let text): return "网络不可用：\(text)"
        case .server(let code, let message): return "服务返回 \(code)：\(message)"
        case .tokenExpired: return "登录已过期，请重新登录"
        case .decoding(let text): return "数据解析失败：\(text)"
        case .notLoggedIn: return "尚未登录小哈换电账号"
        case .sessionLocked: return "登录状态暂时不可读（可能锁屏），稍后自动重试"
        }
    }

    var needsRelogin: Bool { if case .tokenExpired = self { return true }; return false }
}

/// Signs and encrypts requests for switchpowerapi.hellobike.com and logs in through api.hellobike.com.
/// Protocol constants come from the publicly documented mini-program analysis; they are not user credentials.
final class HellobikeBatteryClient {
    static let shared = HellobikeBatteryClient()

    private let baseHost = "https://switchpowerapi.hellobike.com"
    private let loginHost = "https://api.hellobike.com/api"
    private let aesKey = "0199bec97dfa5e0d"
    private let signSecret = "386a09ea946d46f1b4ca3b4e3df8de45"
    private let userAgent = "HelloBike/72685 CFNetwork/3896.300.31 Darwin/27.3.0"
    private let systemCode = "63"
    /// 診斷日誌出口：由 ANTBMSController 接到 App 通用日誌（同時上傳伺服器）
    static var logHandler: ((String) -> Void)?

    private func log(_ message: String) {
        Self.logHandler?("小哈换电：" + message)
    }

    private let loginUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"

    var session: HellobikeBatterySession? {
        get { HellobikeBatterySessionStore.load() }
        set {
            if let newValue { HellobikeBatterySessionStore.save(newValue) } else { HellobikeBatterySessionStore.delete() }
        }
    }

    // MARK: Login (plain JSON gateway)

    func sendCode(phone: String, completion: @escaping (Result<Void, HellobikeBatteryError>) -> Void) {
        let ssid = Self.makeSSID()
        let body: [String: Any] = ["action": "user.account.sendCodeV2", "systemCode": systemCode,
                                   "env": "pro", "mobile": phone, "ssid": ssid]
        postPlain(loginHost + "?user.account.sendCodeV2", body: body, referer: Self.miniProgramReferer()) { result in
            switch result {
            case .failure(let error): completion(.failure(error))
            case .success(let json):
                if let code = json["code"] as? Int, code != 0 {
                    completion(.failure(.server(code: code, message: (json["msg"] as? String) ?? "")))
                } else {
                    UserDefaults.standard.set(ssid, forKey: "hbPendingSSID")
                    self.log("验证码已发送")
                    completion(.success(()))
                }
            }
        }
    }

    func login(phone: String, code: String, completion: @escaping (Result<HellobikeBatterySession, HellobikeBatteryError>) -> Void) {
        let ssid = UserDefaults.standard.string(forKey: "hbPendingSSID") ?? Self.makeSSID()
        let body: [String: Any] = ["action": "user.account.weixinMobileLogin", "platform": 1, "env": "pro",
                                   "systemCode": systemCode, "channel": 57, "mobile": phone, "code": code, "ssid": ssid]
        postPlain(loginHost + "?user.account.weixinMobileLogin", body: body, referer: Self.miniProgramReferer()) { result in
            switch result {
            case .failure(let error): completion(.failure(error))
            case .success(let json):
                guard let data = json["data"] as? [String: Any],
                      let token = data["token"] as? String, !token.isEmpty else {
                    let code = json["code"] as? Int ?? -1
                    completion(.failure(.server(code: code, message: (json["msg"] as? String) ?? "登录失败")))
                    return
                }
                let session = HellobikeBatterySession(phone: phone, token: token,
                                                      ticket: (data["ticket"] as? String) ?? "", ssid: ssid)
                HellobikeBatterySessionStore.save(session)
                self.log("登录成功（\(session.maskedPhone)）")
                completion(.success(session))
            }
        }
    }

    func logout() {
        log("已退出登录")
        HellobikeBatterySessionStore.delete()
        UserDefaults.standard.removeObject(forKey: "hbPendingSSID")
    }

    // MARK: Business calls (encrypted)

    func fetch(completion: @escaping (Result<HellobikeBatterySnapshot, HellobikeBatteryError>) -> Void) {
        let (loaded, source) = HellobikeBatterySessionStore.loadWithSource()
        guard let session = loaded else {
            completion(.failure(HellobikeBatterySessionStore.keychainUnreadable() ? .sessionLocked : .notLoggedIn))
            return
        }
        if source == .mirror { log("小哈换电：会话来自本地镜像（Keychain 不可读）") }
        call("switchpower.user.getReceiveBatteryInfoV3", extra: [:], session: session) { discovery in
            switch discovery {
            case .failure(let error): completion(.failure(error))
            case .success(let json):
                guard let data = json["data"] as? [String: Any],
                      let list = data["batteryList"] as? [[String: Any]], !list.isEmpty else {
                    completion(.failure(.decoding("账户下没有换电电池")))
                    return
                }
                // 换电后 batteryList 会变化：取 receiveTime 最新的一颗（正在使用的那颗）。
                let first = list.max { a, b in
                    let ta = (a["receiveTime"] as? Double) ?? 0
                    let tb = (b["receiveTime"] as? Double) ?? 0
                    return ta < tb
                } ?? list[0]
                guard let batteryNo = first["batteryNo"] as? String, !batteryNo.isEmpty else {
                    completion(.failure(.decoding("电池编号为空")))
                    return
                }
                self.log("发现电池 \(batteryNo)（账户共 \(list.count) 颗）")
                let batteryType = (first["batteryType"] as? String) ?? ""
                let deadline = (data["deadlineReturnDate"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
                self.fetchLife(batteryNo: batteryNo, session: session) { life in
                    self.fetchStatus(batteryNo: batteryNo, session: session) { status in
                        guard let status else {
                            completion(.failure(.decoding("电池状态获取失败")))
                            return
                        }
                        var snapshot = status
                        snapshot.batteryType = batteryType
                        snapshot.deadline = deadline
                        snapshot.stateOfCharge = life ?? status.stateOfCharge
                        completion(.success(snapshot))
                    }
                }
            }
        }
    }

    private func fetchLife(batteryNo: String, session: HellobikeBatterySession, completion: @escaping (Int?) -> Void) {
        let extra: [String: Any] = ["waitBatteryLifeCmdResultFlag": true, "batteries": [["batteryNo": batteryNo]]]
        call("switchpower.user.getBatteryLifeInfo", extra: extra, session: session) { result in
            guard case .success(let json) = result,
                  let data = json["data"] as? [String: Any],
                  let list = data["bindBatteries"] as? [[String: Any]],
                  let first = list.first,
                  let life = first["batteryLife"] as? Int else { completion(nil); return }
            completion(life)
        }
    }

    private func fetchStatus(batteryNo: String, session: HellobikeBatterySession, completion: @escaping (HellobikeBatterySnapshot?) -> Void) {
        call("swp.li.user.battery.status", extra: ["batteryNo": batteryNo], session: session) { result in
            guard case .success(let json) = result,
                  let data = json["data"] as? [String: Any] else { completion(nil); return }
            let cells = (data["cellVoltageList"] as? [Any])?.compactMap(hbNumber) ?? []
            let temps = [data["batteryTemperatureOne"], data["batteryTemperatureTwo"],
                         data["batteryTemperatureThree"], data["batteryTemperatureFour"]]
                .compactMap(hbNumber)
            let report = hbNumber(data["reportTime"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
            let snapshot = HellobikeBatterySnapshot(batteryNo: batteryNo, batteryType: "",
                                                    stateOfCharge: 0,
                                                    voltage: hbNumber(data["voltage"]) ?? 0,
                                                    current: hbNumber(data["current"]) ?? 0,
                                                    cellVoltages: cells, temperatures: temps,
                                                    environmentTemperature: hbNumber(data["envTemperature"]),
                                                    mosTemperature: hbNumber(data["mosTemperature"]),
                                                    reportTime: report, deadline: nil, fetchedAt: Date())
            completion(snapshot)
        }
    }

    private func call(_ action: String, extra: [String: Any], session: HellobikeBatterySession,
                      completion: @escaping (Result<[String: Any], HellobikeBatteryError>) -> Void) {
        var payload: [String: Any] = ["systemCode": systemCode, "version": "2.1.1", "appVersion": "8.0.79", "action": action]
        extra.forEach { payload[$0.key] = $0.value }
        payload["token"] = session.token
        payload["ticket"] = session.ticket
        payload["chaosChangeBattery"] = true
        guard let plainData = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let plain = String(data: plainData, encoding: .utf8),
              let cipher = Self.aes(plain, key: aesKey, encrypt: true) else {
            completion(.failure(.decoding("请求构造失败"))); return
        }
        let timestamp = String(Int(Date().timeIntervalSince1970 * 1000))
        let nonce = String(format: "%06d", Int.random(in: 100000...999999))
        let signature = Self.hmacSHA1Hex(plain + timestamp + nonce, secret: signSecret)

        var request = URLRequest(url: URL(string: baseHost + "/api?" + action)!)
        request.httpMethod = "POST"
        request.httpBody = cipher.data(using: .utf8)
        request.timeoutInterval = 10
        request.setValue("text/plain;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue(signature, forHTTPHeaderField: "signature")
        request.setValue(nonce, forHTTPHeaderField: "nonce")
        request.setValue(timestamp, forHTTPHeaderField: "timestamp")
        request.setValue(systemCode, forHTTPHeaderField: "systemCode")
        request.setValue("true", forHTTPHeaderField: "chaos")
        request.setValue("pro-1.1.3-beta.1", forHTTPHeaderField: "x-chaos-env")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://m.hellobike.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://m.hellobike.com", forHTTPHeaderField: "Origin")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")

        let started = Date()
        log("API \(action) 请求")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            if let error {
                self.log("API \(action) 失败：\(error.localizedDescription) · \(ms)ms")
                completion(.failure(.network(error.localizedDescription))); return
            }
            guard let data, let text = String(data: data, encoding: .utf8) else {
                self.log("API \(action) 空响应 · \(ms)ms")
                completion(.failure(.decoding("响应为空"))); return
            }
            var jsonText = text
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") {
                guard let plain = Self.aes(text, key: self.aesKey, encrypt: false) else {
                    completion(.failure(.decoding("响应解密失败"))); return
                }
                jsonText = plain
            }
            guard let jsonData = jsonText.data(using: .utf8),
                  let json = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any] else {
                completion(.failure(.decoding("响应不是 JSON"))); return
            }
            let code = json["code"] as? Int ?? -1
            let msg = json["msg"] as? String ?? ""
            self.log("API \(action) → code=\(code) \(msg) · \(ms)ms · \(data.count)B")
            if code == 103 {
                completion(.failure(.tokenExpired)); return
            }
            completion(.success(json))
        }.resume()
    }

    private func postPlain(_ url: String, body: [String: Any], referer: String,
                           completion: @escaping (Result<[String: Any], HellobikeBatteryError>) -> Void) {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(loginUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        let started = Date()
        let action = body["action"] as? String ?? "login"
        log("登录接口 \(action) 请求")
        URLSession.shared.dataTask(with: request) { data, _, error in
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            if let error {
                self.log("登录接口 \(action) 失败：\(error.localizedDescription) · \(ms)ms")
                completion(.failure(.network(error.localizedDescription))); return
            }
            guard let data, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                self.log("登录接口 \(action) 响应异常 · \(ms)ms")
                completion(.failure(.decoding("登录响应异常"))); return
            }
            let code = json["code"] as? Int ?? -1
            let msg = json["msg"] as? String ?? ""
            self.log("登录接口 \(action) → code=\(code) \(msg) · \(ms)ms")
            completion(.success(json))
        }.resume()
    }

    // MARK: Crypto

    static func aes(_ text: String, key: String, encrypt: Bool) -> String? {
        let keyData = Array(key.utf8)
        guard keyData.count == kCCKeySizeAES128 else { return nil }
        let input: Data
        if encrypt {
            guard let data = text.data(using: .utf8) else { return nil }
            input = data
        } else {
            let cleaned = text.components(separatedBy: .whitespacesAndNewlines).joined()
            var base64 = cleaned
            let pad = (4 - cleaned.count % 4) % 4
            if pad > 0 { base64 += String(repeating: "=", count: pad) }
            guard let data = Data(base64Encoded: base64) else { return nil }
            input = data
        }
        let outputLength = input.count + kCCBlockSizeAES128
        var output = Data(count: outputLength)
        var written = 0
        let status = output.withUnsafeMutableBytes { outBytes -> CCCryptorStatus in
            input.withUnsafeBytes { inBytes in
                CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionPKCS7Padding), keyData, keyData.count, keyData,
                        inBytes.baseAddress, input.count, outBytes.baseAddress, outputLength, &written)
            }
        }
        guard status == kCCSuccess else { return nil }
        let result = output.prefix(written)
        return encrypt ? result.base64EncodedString() : String(data: result, encoding: .utf8)
    }

    static func hmacSHA1Hex(_ text: String, secret: String) -> String {
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(text.utf8), using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    static func makeSSID() -> String {
        let letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        let random = String((0..<15).map { _ in letters.randomElement()! })
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd"
        return random + "_" + formatter.string(from: Date())
    }

    static func miniProgramReferer() -> String {
        "https://servicewechat.com/wx9d7f582059211357/12/page-frame.html"
    }
}

// MARK: - Polling source

/// Polls the Hellobike cloud battery while mirroring is active.
/// Serialized requests, 60s cadence, exponential backoff and a circuit breaker on repeated failures.
final class HellobikeBatterySource {
    private(set) var snapshot: HellobikeBatterySnapshot?
    private(set) var lastError: HellobikeBatteryError?
    private(set) var isBusy = false
    private var timer: Timer?
    private var failures = 0
    private var suspendedUntil: Date?
    private var lastAttempt: Date?

    var interval: TimeInterval = 60
    var onUpdate: ((HellobikeBatterySnapshot?, HellobikeBatteryError?) -> Void)?
    var onLog: ((String) -> Void)?

    var isActive: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        scheduleNext()
        refresh(force: true)
    }

    /// 定时轮询加入 ±20% 抖动，避免固定节拍形成机器特征。
    private func scheduleNext() {
        timer?.invalidate()
        let jittered = interval * Double.random(in: 0.8...1.2)
        timer = Timer.scheduledTimer(withTimeInterval: jittered, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.refresh(force: false)
            self.scheduleNext()
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil
    }

    /// Called when the app becomes active or mirroring starts.
    func refreshIfStale(maxAge: TimeInterval = 45) {
        guard let snapshot else { refresh(force: true); return }
        if Date().timeIntervalSince(snapshot.fetchedAt) > maxAge { refresh(force: true) }
    }

    func refresh(force: Bool = false) {
        if let until = suspendedUntil, Date() < until {
            if force { onLog?("小哈电池：连败熔断中，\(Int(until.timeIntervalSinceNow)) 秒后重试") }
            return
        }
        if isBusy { return }
        if let lastAttempt, !force, Date().timeIntervalSince(lastAttempt) < 5 { return }
        isBusy = true
        lastAttempt = Date()
        HellobikeBatteryClient.shared.fetch { [weak self] result in
            guard let self else { return }
            DispatchQueue.main.async {
                self.isBusy = false
                switch result {
                case .success(let snapshot):
                    self.failures = 0
                    self.suspendedUntil = nil
                    self.lastError = nil
                    let previous = self.snapshot
                    self.snapshot = snapshot
                    if let previous, previous.batteryNo != snapshot.batteryNo {
                        self.onLog?("小哈电池：已更换 \(previous.tailNumber) → \(snapshot.tailNumber)")
                    }
                    self.onUpdate?(snapshot, nil)
                case .failure(let error):
                    self.failures += 1
                    self.lastError = error
                    if case .sessionLocked = error {
                        self.suspendedUntil = Date().addingTimeInterval(60)
                        self.onLog?("小哈电池：\(error.localizedDescription)")
                        self.onUpdate?(self.snapshot, error)
                        return
                    }
                    if error.needsRelogin {
                        if HellobikeBatterySessionStore.load() != nil {
                            self.stop()
                            self.onLog?("小哈电池：\(error.localizedDescription)")
                        } else {
                            // 设备锁屏时 Keychain 可能不可读；这不是真的登出，稍后重试即可。
                            self.suspendedUntil = Date().addingTimeInterval(60)
                            self.onLog?("小哈电池：登录状态暂时不可读（可能锁屏），60 秒后重试")
                        }
                    } else if self.failures >= 3 {
                        self.suspendedUntil = Date().addingTimeInterval(600)
                        self.onLog?("小哈电池：连续失败 \(self.failures) 次，暂停 10 分钟")
                    } else {
                        self.onLog?("小哈电池：\(error.localizedDescription)")
                    }
                    self.onUpdate?(self.snapshot, error)
                }
            }
        }
    }
}

// MARK: - Source mode

enum BMSSourceMode: Int, CaseIterable {
    case off = 0
    case onboard = 1
    case hellobike = 2
    case bleBroadcast = 3

    var title: String {
        switch self {
        case .off: return CWL("关闭")
        case .onboard: return CWL("仪表原生")
        case .hellobike: return CWL("小哈换电（云端）")
        case .bleBroadcast: return CWL("蓝牙广播（选配）")
        }
    }

    /// 设置页「数据来源」只暴露这三项；`.bleBroadcast` 暂不在菜单中展示。
    static let menuItems: [BMSSourceMode] = [.off, .onboard, .hellobike]

    static func menuIndex(for mode: BMSSourceMode) -> Int {
        menuItems.firstIndex(of: mode) ?? 0
    }

    static let defaultsKey = "bmsSourceMode"

    static var saved: BMSSourceMode {
        get { BMSSourceMode(rawValue: UserDefaults.standard.integer(forKey: defaultsKey)) ?? .off }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}
