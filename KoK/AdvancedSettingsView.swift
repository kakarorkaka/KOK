//
//  AdvancedSettingsView.swift
//  KoK
//
//  设置 ▸ 高级：只留平时不用碰的识别与提示词。
//  个人记录、词典、保存与使用统计属于「个人」页。
//

import SwiftUI

enum AdvancedSettingsSection: String, CaseIterable, Identifiable {
    case voice, prompts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .voice: return "语音识别"
        case .prompts: return "提示词"
        }
    }
}

struct AdvancedSettingsTab: View {
    @ObservedObject private var router = SettingsRouter.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Picker("", selection: $router.advancedSection) {
                    ForEach(AdvancedSettingsSection.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .accessibilityLabel("高级设置分类")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, KOKSettings.pagePadding + KOKSettings.rowPaddingH)
            .padding(.top, 14)
            .padding(.bottom, 2)
            .frame(maxWidth: KOKSettings.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)

            switch router.advancedSection {
            case .voice:
                VoiceAdvancedSettings()
            case .prompts:
                SettingsPage("提示词", subtitle: "系统提示词通常不用改") {
                    PromptSettingsContent()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.clear)
        .kokAnimation(KOKMotion.surface, value: router.advancedSection)
    }
}
