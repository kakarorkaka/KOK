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

/// 语音 HUD 底部提示（纯函数，便于单元测试）。
///
/// 录音 / 收尾期间面板不抢焦点，临时装的全局 Esc 监听在 macOS 上需要「辅助功能」授权；
/// 未授权时这个监听收不到按键。HUD 必须如实说明，并指出 HUD 右上角的 ✕ 仍可取消——
/// 不能一边假装 Esc 可用，一边静默失效。
enum VoiceHUDCopy {
    static let trustedListening = "选中内容会一起带上 · 松开后确认发送 · Esc 取消"
    static let trustedListeningAutoSend = "选中内容会一起带上 · 松开后直接发送 · Esc 取消"
    static let trustedTranscribing = "正在整理识别结果…"
    static let trustedTranscribingAutoSend = "正在整理并发送…"
    static let untrusted = "未授权辅助功能：抓不到选中内容，Esc 取消不可用；可点右上角 ✕ 取消"

    static func hint(
        accessibilityTrusted: Bool,
        listening: Bool,
        autoSend: Bool = false
    ) -> String {
        if !accessibilityTrusted { return untrusted }
        if listening {
            return autoSend ? trustedListeningAutoSend : trustedListening
        }
        return autoSend ? trustedTranscribingAutoSend : trustedTranscribing
    }
}
