//
//  VoiceSettingsView.swift
//  KoK
//
//  设置 ▸ 语音：只保留每天会改的两件事——语音提问怎么发、语音输入怎么整理。
//  识别引擎与模型在「高级」，词典、历史、保存和统计在「个人」。
//

import SwiftUI

struct VoiceSettingsTab: View {
    @AppStorage("voice_chat_auto_send") private var voiceChatAutoSend = true
    @AppStorage("voice_typing_fn_mode") private var voiceTypingFnMode = VoiceTypingController.FnMode.toggle.rawValue
    @AppStorage("voice_typing_polish") private var voiceTypingPolish = true
    @AppStorage(VoicePolishLevel.defaultsKey) private var polishLevelRaw = VoicePolishLevel.standard.rawValue

    @ObservedObject private var hotKeys = HotKeyManager.shared
    @ObservedObject private var voiceShortcuts = VoiceShortcutManager.shared

    private var chatShortcutLabel: String {
        hotKeys.shortcut(for: .chat)?.displayString ?? "未设置"
    }

    private var shortVoiceShortcut: String {
        voiceShortcuts.shortcut.displayString
    }

    private var voiceMode: VoiceTypingController.FnMode {
        VoiceTypingController.FnMode(rawValue: voiceTypingFnMode) ?? .toggle
    }

    var body: some View {
        SettingsPage("语音", subtitle: "语音提问和说话落字") {
            SettingsSectionHeader("语音提问", hint: "按住 \(chatShortcutLabel) 说话")
            SettingsCard {
                SettingsToggleRow(
                    "识别后直接发送",
                    subtitle: "松开就直接发出；关闭后先放进输入框确认",
                    isOn: $voiceChatAutoSend
                )
            }
            SettingsNote("关闭后，识别结果会先放进输入框，可修改后再发送。")

            SettingsSectionHeader(
                "语音输入",
                hint: voiceShortcuts.shortcut.isEnabled
                    ? "快捷键 \(shortVoiceShortcut)"
                    : "尚未设置快捷键"
            )
            SettingsCard {
                VStack(spacing: 0) {
                    if voiceShortcuts.shortcut.isEnabled {
                        SettingsRow("触发方式", subtitle: voiceModeSubtitle) {
                            Picker("", selection: $voiceTypingFnMode) {
                                ForEach(VoiceTypingController.FnMode.allCases) { mode in
                                    Text(mode.title).tag(mode.rawValue)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 225)
                            .accessibilityLabel("语音输入触发方式")
                        }
                    } else {
                        SettingsRow("触发方式", subtitle: "先到「通用」里设置一个快捷键") {
                            Button("去设置") { SettingsRouter.shared.tab = .general }
                                .buttonStyle(KOKSubtleButtonStyle())
                        }
                    }

                    SettingsRowDivider()
                    SettingsToggleRow("语音输入后 AI 整理", isOn: $voiceTypingPolish)

                    if voiceTypingPolish {
                        SettingsRowDivider()
                        SettingsRow(
                            "整理力度",
                            subtitle: VoicePolishLevel(rawValue: polishLevelRaw)?.detail
                                ?? VoicePolishLevel.standard.detail
                        ) {
                            Picker("", selection: $polishLevelRaw) {
                                ForEach(VoicePolishLevel.allCases) { level in
                                    Text(level.title).tag(level.rawValue)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .fixedSize()
                            .accessibilityLabel("整理力度")
                        }
                    }
                }
            }
            .kokAnimation(KOKMotion.layout, value: voiceTypingPolish)
            .kokAnimation(KOKMotion.layout, value: voiceShortcuts.shortcut.isEnabled)

            SettingsNote("语音输入快捷键与权限在「通用」里修改。使用 Fn 时，请把系统「按下 Fn 键时」设为「不执行任何操作」。")
            SettingsNote("整理力度越高，改写越多；每次整理都会在本地校验数字、术语和语言，失败时保留原始转写。")
        }
        .onAppear {
            VoiceShortcutManager.shared.ensureRunning()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            VoiceShortcutManager.shared.ensureRunning()
        }
    }

    private var voiceModeSubtitle: String {
        switch voiceMode {
        case .toggle: return "按一下开始，再按一下结束"
        case .hold: return "按住说话，松开后落入光标"
        }
    }
}
