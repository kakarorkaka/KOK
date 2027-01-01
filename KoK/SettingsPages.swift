import SwiftUI

struct GeneralSettingsPage: View {
    var body: some View {
        SettingsPage(SettingsTab.general.title) {
            SettingsSectionHeader("外观与入门")
            SettingsCard {
                VStack(spacing: 0) {
                    AppearanceSettingsRow()
                    SettingsRowDivider()
                    SettingsRow("权限与使用引导") {
                        Button("查看权限") { SettingsRouter.shared.tab = .permissions }
                        Button("重新查看引导") { SettingsRouter.shared.showGuide?() }
                    }
                    .buttonStyle(KOKSubtleButtonStyle())
                }
            }
            SettingsSectionHeader("启动")
            SettingsCard { LaunchAtLoginRow() }
            ShortcutSettingsSection()
        }
        .keepsVoiceInputShortcutRunning()
    }
}

// MARK: - 快捷任务

/// 「翻译」任务页：最常改的翻译快捷键与翻译服务放在一起。
/// 提示词、服务商接口等技术配置仍在「AI 服务」与「通用」里，旧入口照常可达。
struct TranslationSettingsPage: View {
    var body: some View {
        SettingsPage(SettingsTask.translation.title) {
            BackToActions()
            SettingsCard {
                TranslationShortcutSection()
                SettingsRowDivider()
                TranslationDirectionRow(model: ChatPanelController.shared.viewModel)
                SettingsRowDivider()
                TranslationServiceRow(title: "翻译服务")
            }
            .padding(.top, KOKSettings.firstGroupInset)
            SettingsNote("翻译时，选中的文字会发给所选服务。更改目标语言不会重新发送当前原文。")
            Button("管理服务商…") {
                SettingsRouter.shared.tab = .models
            }
            .buttonStyle(KOKLinkButtonStyle())
            .padding(.leading, KOKSettings.rowPaddingH - KOKLinkButtonStyle.horizontalInset)
            .padding(.top, 8)
        }
    }
}

private struct TranslationDirectionRow: View {
    @ObservedObject var model: ChatViewModel

    var body: some View {
        SettingsRow("目标语言", subtitle: model.direction == .auto ? "中文译成英文，其他语言译成中文" : nil) {
            Picker("目标语言", selection: Binding(get: { model.direction }, set: model.setPreferredDirection)) {
                ForEach(TranslateDirection.allCases) { direction in
                    Text(direction.title).tag(direction)
                }
            }
            .labelsHidden().fixedSize().accessibilityLabel("目标语言")
        }
    }
}

/// 「语音输入」任务页：启用、快捷键、整理开关与选项、识别和整理服务都在这一页。
struct VoiceInputSettingsPage: View {
    @AppStorage("voice_typing_polish") private var polish = true

    @State private var sample = ""
    @State private var practiceID = UUID()
    @FocusState private var practicing: Bool
    @ObservedObject private var shortcuts = VoiceShortcutManager.shared
    @AppStorage("voice_typing_fn_mode") private var fnMode = VoiceTypingController.FnMode.smart.rawValue

    var body: some View {
        SettingsPage(SettingsTask.voiceInput.title,
                     subtitle: shortcuts.shortcut.isEnabled
                        ? VoiceTypingController.FnMode.resolve(fnMode, for: shortcuts.shortcut).detail
                        : "开启语音输入后，可以在当前应用里听写或发出指令。") {
            if shortcuts.shortcut.isEnabled {
                SettingsSectionHeader("试试听写", actionTitle: sample.isEmpty ? nil : "清空") { sample = "" }
                SettingsCard {
                    TextField("点这里，再用 \(shortcuts.shortcut.displayString) 听写一句话", text: $sample, axis: .vertical)
                        .focused($practicing)
                        .onChange(of: practicing) { _, focused in
                            if focused {
                                practiceID = UUID()
                                VoicePractice.shared.focus(practiceID) { sample = $0 }
                            } else {
                                VoicePractice.shared.blur(practiceID)
                            }
                        }
                        .onDisappear { VoicePractice.shared.blur(practiceID) }
                        .lineLimit(2...4).textFieldStyle(.plain).font(KOKType.control)
                        .padding(14).accessibilityLabel("听写练习区")
                }
                SettingsNote("练习不写入历史或剪贴板。" + (polish ? "除本地处理的简单短句外，识别结果会发送给整理服务。" : "") + "云端识别需发送音频。")
            }
            SettingsSectionHeader("按键与指令")
            VoiceBehaviorCard()

            SettingsSectionHeader("语音提问")
            VoiceChatCard()
            if shortcuts.shortcut == .functionKey {
                DisclosureGroup("Fn 同时弹出表情或切换输入法？") {
                    Text("在 macOS「系统设置 → 键盘」中，将「按下地球键时」设为「不执行任何操作」。")
                        .font(KOKType.control).foregroundStyle(KOKColor.inkSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                }.font(KOKType.control).padding(.top, 12)
            }
            SettingsSectionHeader("识别服务", actionTitle: "管理服务商…") {
                SettingsRouter.shared.tab = .models
            }
            SettingsCard { VoiceRecognitionSelectionRow() }
            VoiceRecognitionConfiguration()

            if polish {
                SettingsSectionHeader("整理服务")
                SettingsCard { VoiceCleanupServiceRow() }
                SettingsNote("识别出的文字会发给整理服务。关闭「自动整理」即可跳过。")
            }
        }
        .keepsVoiceInputShortcutRunning()
    }
}

struct PermissionsPage: View {
    var body: some View {
        SettingsPage(SettingsTab.permissions.title) {
            PermissionSettingsSection()
            SettingsSectionHeader("上下文与隐私")
            SettingsCard {
                SettingsRow("选区与图片", subtitle: "发起指令时，KoK 会尝试带入选中的文字或指向的图片。发送前可以移除预览中的材料。") {
                    Image(systemName: "selection.pin.in.out").accessibilityHidden(true)
                }
                SettingsRowDivider()
                SettingsRow("语音与模型", subtitle: "使用云端识别时，音频会发给识别服务。自动整理和 AI 提问使用各自选定的服务。") {
                    Button("查看服务") { SettingsRouter.shared.tab = .models }.buttonStyle(KOKLinkButtonStyle())
                }
                SettingsRowDivider()
                SettingsRow("本机记录", subtitle: "管理已保存的历史、常用词和术语。") {
                    Button("管理记录") { SettingsRouter.shared.tab = .personal }.buttonStyle(KOKLinkButtonStyle())
                }
            }
        }
    }
}

struct PersonalDataPage: View {
    var body: some View {
        SettingsPage(SettingsTab.personal.title) {
            PersonalSectionsView()
        }
    }
}

// MARK: - 更新与关于（高级页用）

/// 更新：自动检查与手动检查。
struct UpdateSettingsSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("更新")
            SettingsCard {
                VStack(spacing: 0) {
                    AutomaticUpdateRow()
                    SettingsRowDivider()
                    SettingsRawRow(verticalPadding: 8) {
                        HStack(spacing: 10) {
                            Button {
                                UpdaterBridge.requestCheck()
                            } label: {
                                Label("检查更新…", systemImage: "arrow.down.circle")
                            }
                            .buttonStyle(KOKLinkButtonStyle())
                        }
                    }
                }
            }
        }
    }
}

/// 关于：版本、ICP 备案号、官网。
struct AboutSettingsSection: View {
    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("关于")
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsRow("版本") {
                        Text(appVersion)
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(KOKColor.inkSecondary)
                    }
                    if !KOKLegal.icpNumber.isEmpty {
                        SettingsRowDivider()
                        SettingsRow("ICP 备案号") {
                            Text(KOKLegal.icpNumber)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(KOKColor.inkSecondary)
                        }
                    }
                    SettingsRowDivider()
                    SettingsRawRow(verticalPadding: 8) {
                        Button {
                            NSWorkspace.shared.open(KOKLegal.website)
                        } label: {
                            Label("openvoice.top", systemImage: "arrow.up.right")
                        }
                        .buttonStyle(KOKLinkButtonStyle())
                    }
                }
            }
        }
    }
}

private struct BackToActions: View {
    var body: some View {
        Button { SettingsRouter.shared.task = .actions } label: {
            Label("我的动作", systemImage: "chevron.left")
        }.buttonStyle(KOKLinkButtonStyle()).padding(.horizontal, KOKSettings.rowPaddingH).padding(.top, 10)
    }
}
