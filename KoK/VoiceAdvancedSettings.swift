//
//  VoiceAdvancedSettings.swift
//  KoK
//
//  设置 ▸ 高级 ▸ 语音识别。只放识别与整理的细节；
//  个人词典、语音历史、统计属于「个人」页。
//

import AppKit
import SwiftUI

struct VoiceAdvancedSettings: View {
    @AppStorage("voice_locale") private var voiceLocale = VoiceLocale.chinese.rawValue
    @AppStorage("voice_typing_polish") private var voiceTypingPolish = true
    @AppStorage("voice_typing_app_tone") private var voiceTypingAppTone = true
    @AppStorage("voice_typing_disable_thinking") private var disableThinking = true
    @AppStorage(VoiceRecognitionSettings.backendKey) private var recognitionBackend = VoiceRecognitionBackend.builtinHyASR.rawValue
    /// 腾讯云凭据走安全存储（Keychain），不再放在 UserDefaults 里。
    @State private var tencentAppID = ""
    @State private var tencentSecretID = ""
    @State private var tencentSecretKey = ""

    @ObservedObject private var engineManager = EngineManager.shared
    @State private var metricsSummary: VoiceMetricsSummary?

    private var usingCloudHyASR: Bool {
        recognitionBackend == VoiceRecognitionBackend.builtinHyASR.rawValue
            || recognitionBackend == VoiceRecognitionBackend.tencentHyASR.rawValue
    }

    private var usingCustomTencentCredentials: Bool {
        recognitionBackend == VoiceRecognitionBackend.tencentHyASR.rawValue
    }

    private var recognitionEngineSubtitle: String {
        switch VoiceRecognitionBackend(rawValue: recognitionBackend) ?? .builtinHyASR {
        case .system: return VoiceInputService.preferredVoiceEngineDescription
        case .builtinHyASR: return "KoK 内置 · 实时流式"
        case .tencentHyASR: return "腾讯云 · 实时流式"
        }
    }

    /// 三个字段写回安全存储；任一字段变化都整体落盘。
    private func persistTencentCredentials() {
        VoiceRecognitionSettings.setTencentConfiguration(
            appID: tencentAppID,
            secretID: tencentSecretID,
            secretKey: tencentSecretKey
        )
    }

    private func loadTencentCredentials() {
        let credentials = SecureCredentials.shared
        tencentAppID = credentials.value(for: CredentialAccount.tencentAppID, legacyKey: VoiceRecognitionSettings.tencentAppIDKey) ?? ""
        tencentSecretID = credentials.value(for: CredentialAccount.tencentSecretID, legacyKey: VoiceRecognitionSettings.tencentSecretIDKey) ?? ""
        tencentSecretKey = credentials.value(for: CredentialAccount.tencentSecretKey, legacyKey: VoiceRecognitionSettings.tencentSecretKeyKey) ?? ""
    }

    private var tencentHyASRConfigured: Bool {
        !tencentAppID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !tencentSecretID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !tencentSecretKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        SettingsPage(
            "识别与整理",
            subtitle: "通常保持自动即可；下面的选项供需要时调整"
        ) {
            SettingsSectionHeader("语音识别", hint: usingCloudHyASR ? "录音会上传" : "在本机完成")
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsRow("识别引擎", subtitle: recognitionEngineSubtitle) {
                        Picker("", selection: $recognitionBackend) {
                            ForEach(VoiceRecognitionBackend.allCases) { backend in
                                Text(backend.title).tag(backend.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                        .accessibilityLabel("识别引擎")
                    }

                    if !usingCloudHyASR {
                        SettingsRowDivider()
                        SettingsRow("识别语言") {
                            Picker("", selection: $voiceLocale) {
                                ForEach(VoiceLocale.allCases) { locale in
                                    Text(locale.title).tag(locale.rawValue)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .fixedSize()
                            .accessibilityLabel("识别语言")
                            .onChange(of: voiceLocale) { _, newValue in
                                VoiceInputService.prewarmVoiceModel(localeIdentifier: newValue)
                            }
                        }
                    }
                }
            }

            if usingCloudHyASR {
                SettingsSectionHeader(
                    usingCustomTencentCredentials ? "腾讯云混元 ASR" : "KoK 内置混元 ASR",
                    hint: usingCustomTencentCredentials ? "自有凭证" : "免配置 · 直连腾讯云"
                )
                if usingCustomTencentCredentials {
                    SettingsCard {
                        VStack(spacing: 0) {
                            SettingsFieldRow("AppID") {
                                SettingsTextField(placeholder: "腾讯云账号 AppID", text: $tencentAppID)
                                    .accessibilityLabel("腾讯云 AppID")
                            }
                            SettingsRowDivider()
                            SettingsFieldRow("SecretID") {
                                SettingsTextField(placeholder: "访问管理里的 SecretId", text: $tencentSecretID)
                                    .accessibilityLabel("腾讯云 SecretID")
                            }
                            SettingsRowDivider()
                            SettingsFieldRow("SecretKey") {
                                SettingsTextField(placeholder: "访问管理里的 SecretKey", text: $tencentSecretKey, isSecure: true)
                                    .accessibilityLabel("腾讯云 SecretKey")
                            }
                        }
                    }
                    SettingsNote("需要在腾讯云开通 Hy-ASR，并给当前子账号授予 QcloudASRFullAccess；按量计费。")
                    if !tencentHyASRConfigured {
                        SettingsNote("还没有填完整的腾讯云凭证；开始语音输入时会失败并提示。")
                    }
                } else {
                    SettingsNote("免配置：音频直接发到腾讯云语音识别；中转只负责签名和每日限额。")
                }
                SettingsNote("选混元 ASR 后，录音会发送到腾讯云；不想上传时切回「系统（本机）」。")
            }

            SettingsSectionHeader("整理", hint: voiceTypingPolish ? "已开启" : "在语音页开启后可用")
            SettingsCard {
                if voiceTypingPolish {
                    VStack(spacing: 0) {
                        SettingsToggleRow("按目标 App 调整语气", isOn: $voiceTypingAppTone)
                        SettingsRowDivider()
                        SettingsRow("语音整理模型") {
                            if engineManager.chatEngines.isEmpty {
                                Text("先添加对话服务")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(KOKColor.inkSecondary)
                            } else {
                                Picker("", selection: Binding<UUID?>(
                                    get: { engineManager.voiceCleanupEngineId },
                                    set: { id in engineManager.selectVoiceCleanupEngine(id: id) }
                                )) {
                                    Section {
                                        Text("跟随当前对话服务").tag(UUID?.none)
                                    }
                                    ForEach(engineManager.engineGroups(chatOnly: true)) { group in
                                        Section(group.providerName) {
                                            ForEach(group.engines) { engine in
                                                Text(engine.name).tag(Optional(engine.id))
                                            }
                                        }
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .fixedSize()
                                .accessibilityLabel("语音整理模型")
                            }
                        }
                        SettingsRowDivider()
                        SettingsToggleRow("整理时关闭思考模式", subtitle: "更快、更省；目前只对 DeepSeek 官方接口生效", isOn: $disableThinking)
                    }
                } else {
                    SettingsRawRow {
                        Text("在「语音」页开启 AI 整理后，可以在这里调整语气、模型和思考模式。")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkSecondary)
                    }
                }
            }
            .kokAnimation(KOKMotion.layout, value: voiceTypingPolish)

            SettingsSectionHeader("语音性能", hint: "最近 30 天")
            SettingsCard {
                VStack(spacing: 0) {
                    if let summary = metricsSummary, summary.count > 0 {
                        metricRow("语音输入", "\(summary.count) 次")
                        SettingsRowDivider()
                        metricRow("插入成功 / 回退", "\(summary.insertedCount) / \(summary.fallbackCount)")
                        SettingsRowDivider()
                        metricRow("输入 / 输出 tokens", "\(summary.inputTokens) / \(summary.outputTokens)")
                        if summary.cachedInputTokens > 0 || summary.reasoningTokens > 0 {
                            SettingsRowDivider()
                            metricRow("缓存输入 / 思考 tokens", "\(summary.cachedInputTokens) / \(summary.reasoningTokens)")
                        }
                        SettingsRowDivider()
                        metricRow("总延迟 P50 / P95", "\(formatLatency(summary.totalLatencyP50)) / \(formatLatency(summary.totalLatencyP95))")
                        SettingsRowDivider()
                        metricRow("转写 / AI 整理 P50", "\(formatLatency(summary.sttLatencyP50)) / \(formatLatency(summary.llmLatencyP50))")
                        SettingsRowDivider()
                        metricRow("AI 整理有改动", "\(summary.aiAppliedCount) / \(summary.usedAICount)")
                    } else {
                        SettingsRawRow {
                            Text("还没有性能数据，用几次语音输入后回来查看")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkMuted)
                        }
                    }
                }
            }
            SettingsNote("只记录耗时、token 数、目标 App、模型和结果，不记录转写文字；全部在本机。")
        }
        .onAppear {
            loadTencentCredentials()
            refreshMetrics()
        }
        .onChange(of: tencentAppID) { _, _ in persistTencentCredentials() }
        .onChange(of: tencentSecretID) { _, _ in persistTencentCredentials() }
        .onChange(of: tencentSecretKey) { _, _ in persistTencentCredentials() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshMetrics()
        }
    }

    private func metricRow(_ title: String, _ value: String) -> some View {
        SettingsRow(title) {
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(KOKColor.inkSecondary)
        }
    }

    private func refreshMetrics() {
        metricsSummary = VoiceMetricsStore.shared.summary(days: 30)
    }

    private func formatLatency(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "—" }
        if seconds < 1 {
            return String(format: "%.0f ms", seconds * 1000)
        }
        return String(format: "%.2f s", seconds)
    }
}
