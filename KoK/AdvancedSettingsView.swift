//
//  AdvancedSettingsView.swift
//  KoK
//
//  设置 ▸ 高级：低频的识别、提示词和用量都收在这里，不再占主界面心智。
//

import SwiftUI

enum AdvancedSettingsSection: String, CaseIterable, Identifiable {
    case voice, prompts, usage, privacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .voice: return "语音识别"
        case .prompts: return "提示词"
        case .usage: return "用量"
        case .privacy: return "隐私"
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
            case .usage:
                OverviewSettingsTab()
            case .privacy:
                PrivacySettingsContent()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.clear)
        .kokAnimation(KOKMotion.surface, value: router.advancedSection)
    }
}

private struct PrivacySettingsContent: View {
    @AppStorage("keep_conversation") private var keepConversation = false
    @State private var confirmingDisableKeepConversation = false

    var body: some View {
        SettingsPage("隐私", subtitle: "本机记录了什么、何时删除") {
            SettingsSectionHeader("对话记录", hint: "全部只保存在本机")
            SettingsCard {
                SettingsToggleRow(
                    "退出后保留当前对话",
                    subtitle: "打开后存到本机，下次启动恢复",
                    isOn: Binding(
                        get: { keepConversation },
                        set: { newValue in
                            guard !newValue else {
                                keepConversation = true
                                return
                            }
                            if FileManager.default.fileExists(atPath: ConversationStore.shared.storedURL.path) {
                                confirmingDisableKeepConversation = true
                            } else {
                                keepConversation = false
                                ConversationStore.shared.delete()
                            }
                        }
                    )
                )
                .alert(
                    "关闭并删除已保存的对话？",
                    isPresented: $confirmingDisableKeepConversation
                ) {
                    Button("关闭并删除", role: .destructive) {
                        keepConversation = false
                        ConversationStore.shared.delete()
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("关闭后不再保存或恢复对话；本机已经保存的这一段会一起删除。")
                }
            }
            SettingsNote("点「新对话」会清空当前对话，并在 6 秒内可以撤销。截图和参考图不会被保存。")
        }
    }
}
