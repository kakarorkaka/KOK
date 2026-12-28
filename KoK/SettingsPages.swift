import SwiftUI

struct GeneralSettingsPage: View {
    var body: some View {
        SettingsPage(SettingsTab.general.title) {
            ShortcutSettingsSection()
            SettingsSectionHeader("启动")
            SettingsCard { LaunchAtLoginRow() }
        }
        .onAppear {
            VoiceShortcutManager.shared.ensureRunning()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            VoiceShortcutManager.shared.ensureRunning()
        }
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
