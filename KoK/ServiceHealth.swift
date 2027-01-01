//
//  ServiceHealth.swift
//  KoK
//
//  服务健康：内置服务的今日额度状态，以及「换用自己的服务」的下一步。
//
//  只有三件事：把额度分成够用 / 紧张 / 用完三档、给出一句能看懂的话、
//  以及在用完时把用户带到能解决问题的地方（添加自己的服务商）。
//

import SwiftUI

/// 内置服务今日额度的档位。
enum BuiltinQuotaLevel: Equatable {
    case healthy
    case low
    case exhausted

    static func classify(_ amount: BuiltinServiceUsage.Amount) -> BuiltinQuotaLevel {
        let remaining = amount.remaining ?? max(0, amount.limit - amount.used)
        return classify(remaining: remaining, limit: amount.limit)
    }

    /// Pro 的「本月额度」也走这套分档
    static func classify(remaining: Int, limit: Int) -> BuiltinQuotaLevel {
        if remaining <= 0 { return .exhausted }
        // 剩余不足两成算紧张：提前提醒，别等到用完才发现。
        if limit > 0, Double(remaining) / Double(limit) < 0.2 { return .low }
        return .healthy
    }
}

enum VoiceQuotaRecovery {
    static func isExhausted(_ message: String) -> Bool {
        message.contains("内置语音识别") && message.contains("用完")
    }

    static func selectSystem(defaults: UserDefaults) {
        defaults.set(VoiceRecognitionBackend.system.rawValue, forKey: VoiceRecognitionSettings.backendKey)
    }

    @MainActor static func useSystem() {
        selectSystem(defaults: .standard)
        Task {
            if !Permissions.voicePermissionSatisfied { await Permissions.grantVoice() }
            let ready = Permissions.voicePermissionSatisfied
            StatusToast.shared.show(
                message: ready ? "已切换到系统识别，按语音快捷键重试" : "已切换到系统识别，授权后可重试",
                systemImage: ready ? "checkmark.circle" : "mic.slash"
            )
        }
    }
}
