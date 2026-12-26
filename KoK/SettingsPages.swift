//
//  SettingsPages.swift
//  KoK
//
//  设置的五个页面里，除「模型配置」「高级」之外的三个：
//  通用设置（快捷键 + 现在用的模型）、权限及偏好、个人数据。
//
//  每页只回答一件事；跨页共用的部件放在 SettingsSharedSections.swift。
//

import SwiftUI

// MARK: - 通用设置

/// 通用设置：按什么键 + 现在用的是哪个模型。这是大多数人唯一需要的一页。
struct GeneralSettingsPage: View {
    var body: some View {
        SettingsPage("通用设置", subtitle: "按什么键、现在用的是哪个模型") {
            ShortcutSettingsSection()

            SettingsSectionHeader("现在用的模型", hint: "改完立即生效")
            ModelUsageCard()
        }
        .onAppear {
            VoiceShortcutManager.shared.ensureRunning()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            VoiceShortcutManager.shared.ensureRunning()
        }
    }
}

// MARK: - 权限及偏好

/// 偏好：只放不影响功能、但每个人口味不同的两项。
struct PreferencesCard: View {
    var body: some View {
        SettingsCard {
            VStack(spacing: 0) {
                LaunchAtLoginRow()
                SettingsRowDivider()
                AutomaticUpdateRow()
            }
        }
    }
}

struct PermissionsPreferencesPage: View {
    var body: some View {
        SettingsPage("权限及偏好", subtitle: "系统授权与开机行为") {
            PermissionSettingsSection()

            SettingsSectionHeader("偏好")
            PreferencesCard()
        }
    }
}

// MARK: - 个人数据

struct PersonalDataPage: View {
    var body: some View {
        SettingsPage("个人数据", subtitle: "语音足迹、历史、词典与本机保存") {
            PersonalSectionsView()
        }
    }
}

// MARK: - 更新与关于（高级页用）

/// 更新：自动检查 + 立即检查 + 当前版本。
struct UpdateSettingsSection: View {
    @AppStorage(UpdaterBridge.automaticChecksKey) private var mirror = true

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("更新", hint: mirror ? "自动检查已开启" : "自动检查已关闭")
            SettingsCard {
                VStack(spacing: 0) {
                    AutomaticUpdateRow()
                    SettingsRowDivider()
                    SettingsRawRow(verticalPadding: 8) {
                        HStack(spacing: 10) {
                            Button {
                                UpdaterBridge.requestCheck()
                            } label: {
                                Label("立即检查更新", systemImage: "arrow.down.circle")
                            }
                            .buttonStyle(KOKLinkButtonStyle())
                            Spacer(minLength: 0)
                            Text("当前版本 \(appVersion)")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkMuted)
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
                            Label("打开官网 openvoice.top", systemImage: "safari")
                        }
                        .buttonStyle(KOKLinkButtonStyle())
                    }
                }
            }
        }
    }
}
