//
//  AdvancedSettingsView.swift
//  KoK
//
//  设置 ▸ 高级：模型、提示词都搬去「模型」页了，这里只留平时几乎不碰的东西——
//  语音性能、健康与诊断、更新、关于。
//

import SwiftUI

struct AdvancedSettingsTab: View {
    var body: some View {
        SettingsPage("高级") {
            SettingsSectionHeader("可选快捷键")
            SettingsCard { OptionalShortcutRow(action: .screenshot) }
            VoicePerformanceSection()

            UsageMetricsSection()

            HealthCenterSection()

            UpdateSettingsSection()

            AboutSettingsSection()
        }
    }
}
