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
        SettingsPage("高级", subtitle: "性能、健康、更新与关于") {
            VoicePerformanceSection()

            UsageMetricsSection()

            HealthCenterSection()

            UpdateSettingsSection()

            AboutSettingsSection()
        }
    }
}
