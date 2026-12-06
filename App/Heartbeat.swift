//
//  Heartbeat.swift
//  CarWithin
//
//  测试专用：每 5 秒写一行心跳（前后台状态 + 内存占用），用来判断
//  App 是崩溃、被系统挂起，还是被系统因内存压力杀掉。
//

import Foundation
import UIKit
import Darwin

enum Heartbeat {
    private static var timer: Timer?
    private static var started = false

    static func start(log: @escaping (String) -> Void) {
        guard !started else { return }
        started = true
        let timer = Timer(timeInterval: 5, repeats: true) { _ in
            let state = UIApplication.shared.applicationState
            let name: String
            switch state {
            case .active: name = "前台"
            case .inactive: name = "非活动"
            case .background: name = "后台"
            @unknown default: name = "未知"
            }
            log(String(format: "心跳：%@ · 内存 %.1f MB · 线程 %d", name, residentMB(), Thread.isMainThread ? 1 : 0))
        }
        RunLoop.main.add(timer, forMode: .common)
        Self.timer = timer
    }

    static func stop() {
        timer?.invalidate(); timer = nil; started = false
    }

    /// 常驻内存（phys_footprint），MB。
    private static func residentMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Double(info.phys_footprint) / (1024 * 1024)
    }
}
