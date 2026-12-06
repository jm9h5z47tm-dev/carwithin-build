//
//  CrashReporter.swift
//  CarWithin
//
//  测试专用：把未捕获异常与致命信号写成一行，下次启动时随日志一起上传。
//  只在 CWLogUploadEnabled 构建里生效（上游构建不含该键）。
//

import Foundation
import Darwin

final class CrashReporter {
    static let shared = CrashReporter()

    private var installed = false
    private var signalFD: Int32 = -1
    private var signalPath: String = ""

    private var crashURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("carwithin-crash.log")
    }

    /// 安装异常/信号处理器。必须在应用启动早期调用。
    func install() {
        guard !installed, LogUploader.isAvailable else { return }
        installed = true
        signalPath = crashURL.path
        signalFD = open(signalPath, O_WRONLY | O_CREAT | O_APPEND, 0o644)

        NSSetUncaughtExceptionHandler { exception in
            let text = "CRASH exception: \(exception.name.rawValue) — \(exception.reason ?? "") \(exception.callStackSymbols.prefix(12).joined(separator: " | "))"
            CrashReporter.shared.append(text)
        }
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP] {
            signal(sig, crashSignalHandler)
        }
    }

    /// 同步写盘（异常路径用）。
    func append(_ text: String) {
        let line = "----- \(Date()) -----\n\(text)\n"
        if let data = line.data(using: .utf8) {
            try? data.write(to: crashURL, options: .atomic)
        }
    }

    /// 上次启动留下的崩溃记录（如果有）。
    func takePrevious() -> String? {
        guard let text = try? String(contentsOf: crashURL, encoding: .utf8), !text.isEmpty else { return nil }
        try? FileManager.default.removeItem(at: crashURL)
        return text
    }
}

/// 信号处理器内部只能用 async-signal-safe 的 write()。
private func crashSignalHandler(_ sig: Int32) {
    let text: String
    switch sig {
    case SIGABRT: text = "CRASH signal SIGABRT (6)\n"
    case SIGSEGV: text = "CRASH signal SIGSEGV (11)\n"
    case SIGBUS: text = "CRASH signal SIGBUS (10)\n"
    case SIGILL: text = "CRASH signal SIGILL (4)\n"
    case SIGFPE: text = "CRASH signal SIGFPE (8)\n"
    case SIGTRAP: text = "CRASH signal SIGTRAP (5)\n"
    default: text = "CRASH signal \(sig)\n"
    }
    let fd = CrashReporter.shared.signalFileDescriptor
    if fd >= 0 {
        text.withCString { ptr in _ = write(fd, ptr, strlen(ptr)) }
    }
    signal(sig, SIG_DFL)
    raise(sig)
}

extension CrashReporter {
    fileprivate var signalFileDescriptor: Int32 { signalFD }
}
