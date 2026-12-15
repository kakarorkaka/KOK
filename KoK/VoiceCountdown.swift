//
//  VoiceCountdown.swift
//  KoK
//
//  按住说话的时长上限：剩余秒数计算与提醒阈值（纯函数，便于单元测试）。
//

import Foundation

enum VoiceCountdown {
    /// 最后这么多秒进入提醒状态（变橙 + 文案提示）
    static let warningSeconds = 10

    /// 剩余秒数：向上取整，最小为 0
    static func remainingSeconds(max: TimeInterval, elapsed: TimeInterval) -> Int {
        let left = max - elapsed
        if left <= 0 { return 0 }
        return Int(ceil(left))
    }

    /// 是不是进入最后 10 秒的提醒区
    static func isNearLimit(remainingSeconds: Int) -> Bool {
        remainingSeconds <= warningSeconds
    }

    /// 普通状态下的倒计时文案
    static func remainingText(remainingSeconds: Int) -> String {
        "还可说 \(remainingSeconds)s"
    }

    /// 快到上限时的提醒文案
    static func warningText(remainingSeconds: Int) -> String {
        "还可说 \(remainingSeconds)s · 快到上限了，松开结束"
    }
}
