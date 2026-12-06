//
//  LogUploader.swift
//  CarWithin
//
//  测试专用：把 App 运行日志实时上传到开发者服务器。
//  仅当 Info.plist 里带有 CWLogUploadEnabled = YES 时才生效（本仓库上游构建不含该键）。
//

import Foundation
import UIKit

final class LogUploader {
    static let shared = LogUploader()

    private let queue = DispatchQueue(label: "com.carwithin.logupload")
    private var buffer: [String] = []
    private var timer: DispatchSourceTimer?
    private var started = false
    private var loggedFailure = false
    private let maxBuffer = 2000
    private let batchLines = 20
    private let flushInterval: TimeInterval = 1

    /// 该构建是否内置上传能力（Info.plist 开关）。
    static var isAvailable: Bool {
        Bundle.main.object(forInfoDictionaryKey: "CWLogUploadEnabled") as? Bool ?? false
    }

    /// 用户是否开启（默认跟随 Info.plist）。
    static var isOn: Bool {
        guard isAvailable else { return false }
        return UserDefaults.standard.object(forKey: "cwLogUploadEnabled") as? Bool ?? true
    }

    static func setOn(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "cwLogUploadEnabled")
        shared.restart()
    }

    private var endpoint: URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "CWLogUploadEndpoint") as? String else { return nil }
        return URL(string: value)
    }

    private var buildTag: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version)(\(build))"
    }

    func restart() {
        queue.async { [weak self] in
            guard let self else { return }
            self.started = false
            self.start()
        }
    }

    func start() {
        guard started == false, Self.isOn, endpoint != nil else { return }
        started = true
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + flushInterval, repeating: flushInterval)
        t.setEventHandler { [weak self] in self?.flushLocked() }
        t.resume()
        timer = t
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.flushLocked()
            self.timer?.cancel()
            self.timer = nil
            self.started = false
        }
    }

    /// 由主线程调用，尽量快。
    func append(_ line: String) {
        guard Self.isOn else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.buffer.append(line)
            if self.buffer.count > self.maxBuffer {
                self.buffer.removeFirst(self.buffer.count - self.maxBuffer)
            }
            if self.buffer.count >= self.batchLines {
                self.flushLocked()
            }
        }
    }

    /// 带本机时间戳的直接日志（UI 之外，例如场景切换）。
    func appendStamped(_ text: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        append(formatter.string(from: Date()) + "  " + text)
    }

    // MARK: - 上传（需在 queue 上调用）

    private func flushLocked() {
        guard let url = endpoint, Self.isOn, !buffer.isEmpty else { return }
        let payload = buffer.joined(separator: "\n")
        buffer.removeAll(keepingCapacity: true)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(UIDevice.current.identifierForVendor?.uuidString ?? "unknown", forHTTPHeaderField: "X-CW-Device")
        request.setValue(buildTag, forHTTPHeaderField: "X-CW-Build")
        request.httpBody = payload.data(using: .utf8)

        URLSession.shared.dataTask(with: request) { [weak self] _, response, error in
            guard let self else { return }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let ok = error == nil && (200..<300).contains(code)
            self.queue.async {
                if ok {
                    self.loggedFailure = false
                } else {
                    // 失败：把这一批放回缓冲区前面，下一轮重试；只记录一次失败。
                    let lines = payload.components(separatedBy: "\n")
                    self.buffer.insert(contentsOf: lines, at: 0)
                    if self.buffer.count > self.maxBuffer {
                        self.buffer.removeFirst(self.buffer.count - self.maxBuffer)
                    }
                    if !self.loggedFailure {
                        self.loggedFailure = true
                        NSLog("[CarWithin] 日志上传失败 code=%d error=%@", code, String(describing: error))
                    }
                }
            }
        }.resume()
    }
}
