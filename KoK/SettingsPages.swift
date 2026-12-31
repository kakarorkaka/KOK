import SwiftUI

struct GeneralSettingsPage: View {
    var body: some View {
        SettingsPage(SettingsTab.general.title) {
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
            .padding(.top, KOKSettings.firstGroupInset)
            DisclosureGroup("所有内置快捷键") { ShortcutSettingsSection() }
                .padding(.horizontal, KOKSettings.rowPaddingH).padding(.top, 18)
            SettingsSectionHeader("启动")
            SettingsCard { LaunchAtLoginRow() }
        }
        .keepsVoiceInputShortcutRunning()
    }
}

// MARK: - 快捷任务

/// 「翻译」任务页：最常改的翻译快捷键与翻译服务放在一起。
/// 提示词、服务商接口等技术配置仍在「服务」与「通用」里，旧入口照常可达。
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

    var body: some View {
        SettingsPage(SettingsTask.voiceInput.title) {
            BackToActions()
            VoiceBehaviorCard()
                .padding(.top, KOKSettings.firstGroupInset)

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
