//
//  SettingsHomeView.swift
//  KoK
//
//  设置首页：所有设置都在这一页，按「常用 → 进阶」从上到下排。
//
//  以前是两套视图加一个「显示全部设置」开关，用户要先决定「我要不要看复杂的那套」。
//  现在只有一页：常用的在顶上（快捷键、现在用的模型、权限、偏好），
//  进阶的往下（大语言模型、语音模型、语音输入、提示词、我的数据、高级），
//  需要什么往下滚就行；侧栏只是这一页的目录，点一下滚到对应分组。
//

import SwiftUI

/// 设置首页的分组锚点：侧栏目录与深链都靠它定位。
enum SettingsAnchor: String, CaseIterable, Identifiable {
    case shortcuts, models, permissions, preferences
    case llm, voiceModel, voice, voiceChat, prompts, myData, advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shortcuts: return "快捷键"
        case .models: return "现在用的模型"
        case .permissions: return "权限"
        case .preferences: return "偏好"
        case .llm: return "大语言模型"
        case .voiceModel: return "语音模型"
        case .voice: return "语音输入"
        case .voiceChat: return "语音提问"
        case .prompts: return "提示词"
        case .myData: return "我的数据"
        case .advanced: return "高级"
        }
    }

    var iconName: String {
        switch self {
        case .shortcuts: return "keyboard"
        case .models: return "cpu"
        case .permissions: return "lock.shield"
        case .preferences: return "slider.horizontal.3"
        case .llm: return "server.rack"
        case .voiceModel: return "waveform"
        case .voice: return "mic"
        case .voiceChat: return "bubble.left.and.text.bubble.right"
        case .prompts: return "text.quote"
        case .myData: return "person.crop.circle"
        case .advanced: return "ellipsis.circle"
        }
    }

    /// 侧栏目录只列分组级入口：模型 / 语音 / 提示词 / 我的数据 / 高级，
    /// 细项仍然在同一页里往下排。
    static var sidebarGroups: [[SettingsAnchor]] {
        [
            [.shortcuts, .models, .permissions, .preferences],
            [.llm, .voiceModel, .voice, .voiceChat, .prompts, .myData, .advanced],
        ]
    }
}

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

struct SettingsHomeView: View {
    @ObservedObject private var router = SettingsRouter.shared
    @ObservedObject private var manager = EngineManager.shared
    @ObservedObject private var voiceShortcuts = VoiceShortcutManager.shared

    var body: some View {
        SettingsPage(
            "设置",
            subtitle: "常用的在上面，进阶的往下；左侧可以快速跳转",
            scrollTarget: $router.scrollTarget
        ) {
            // ── 常用 ─────────────────────────────────────────
            anchor(.shortcuts) {
                ShortcutSettingsSection()
            }

            anchor(.models) {
                SettingsSectionHeader("现在用的模型", hint: "改完立即生效")
                ModelUsageCard()
            }

            anchor(.permissions) {
                PermissionSettingsSection()
            }

            anchor(.preferences) {
                SettingsSectionHeader("偏好")
                PreferencesCard()
            }

            // ── 进阶 ─────────────────────────────────────────
            anchor(.llm) {
                SettingsSectionHeader("大语言模型", hint: "\(manager.providers.count) 个服务商")
                LLMProvidersCard()
            }

            anchor(.voiceModel) {
                SettingsSectionHeader(
                    "语音模型",
                    hint: VoiceRecognitionSettings.backend.sendsAudioToCloud ? "录音会上传" : "在本机完成"
                )
                VoiceModelCard()
            }

            anchor(.voice) {
                SettingsSectionHeader(
                    "语音输入",
                    hint: voiceShortcuts.shortcut.isEnabled ? "快捷键 \(voiceShortcuts.shortcut.displayString)" : "已停用"
                )
                VoiceBehaviorCard()
            }

            anchor(.voiceChat) {
                SettingsSectionHeader("语音提问")
                VoiceChatCard()
            }

            anchor(.prompts) {
                SettingsSectionHeader("提示词", hint: "通常不用改")
                PromptSettingsContent()
            }

            anchor(.myData) {
                SettingsSectionHeader("我的数据", hint: "只保存在本机")
                PersonalSectionsView()
            }

            anchor(.advanced) {
                SettingsSectionHeader("高级", hint: "平时不用碰")
                VoicePerformanceSection()
                HealthCenterSection()
                UpdateSettingsSection()
                AboutSettingsSection()
            }
        }
        .onAppear {
            VoiceShortcutManager.shared.ensureRunning()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            VoiceShortcutManager.shared.ensureRunning()
        }
    }

    /// 给每个分组挂上锚点 id，侧栏与深链靠它滚动定位。
    private func anchor<Content: View>(
        _ anchor: SettingsAnchor,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(anchor.rawValue)
    }
}

// MARK: - 更新与关于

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
