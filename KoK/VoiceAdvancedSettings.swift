//
//  VoiceAdvancedSettings.swift
//  KoK
//
//  设置 ▸ 高级 ▸ 识别与整理。低频、偏后台的语音识别 / 整理 / 词典 / 历史 / 用量
//  都放在这里；主「语音」页只保留用户每天会改的决定。
//

import AppKit
import SwiftUI

struct VoiceAdvancedSettings: View {
    @AppStorage("voice_locale") private var voiceLocale = VoiceLocale.chinese.rawValue
    @AppStorage("voice_typing_polish") private var voiceTypingPolish = true
    @AppStorage("voice_typing_app_tone") private var voiceTypingAppTone = true
    @AppStorage("voice_typing_disable_thinking") private var disableThinking = true
    @AppStorage("voice_history_retention_days") private var historyRetentionDays = VoiceHistoryStore.defaultRetentionDays
    @AppStorage(VoiceRecognitionSettings.backendKey) private var recognitionBackend = VoiceRecognitionBackend.builtinHyASR.rawValue
    @AppStorage(VoiceRecognitionSettings.tencentAppIDKey) private var tencentAppID = ""
    @AppStorage(VoiceRecognitionSettings.tencentSecretIDKey) private var tencentSecretID = ""
    @AppStorage(VoiceRecognitionSettings.tencentSecretKeyKey) private var tencentSecretKey = ""

    @ObservedObject private var dictionary = VoiceDictionaryStore.shared
    @ObservedObject private var history = VoiceHistoryStore.shared
    @ObservedObject private var engineManager = EngineManager.shared
    @ObservedObject private var router = SettingsRouter.shared

    @State private var newTerm = ""
    @State private var showingClearHistory = false
    @State private var dictionaryTermToDelete: String?
    @State private var historyEntryToDelete: VoiceHistoryEntry?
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

    private var tencentHyASRConfigured: Bool {
        !tencentAppID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !tencentSecretID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !tencentSecretKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        SettingsPage(
            "识别与整理",
            subtitle: "通常保持自动即可；下面的选项供需要时调整",
            scrollTarget: $router.pendingScrollID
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

            SettingsSectionHeader("个人词典", hint: "保存在本机")
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsRawRow {
                        HStack(spacing: 8) {
                            SettingsTextField(
                                placeholder: "人名、项目名、术语…",
                                text: $newTerm,
                                onSubmit: addTerm
                            )
                            .accessibilityLabel("自定义词")
                            Button {
                                addTerm()
                            } label: {
                                Label("添加", systemImage: "plus")
                            }
                            .buttonStyle(KOKSubtleButtonStyle())
                            .disabled(trimmedNewTerm.isEmpty || dictionary.terms.count >= VoiceDictionaryStore.maxTerms)
                        }
                    }

                    if dictionary.terms.isEmpty {
                        SettingsRowDivider()
                        SettingsRawRow {
                            Text("还没有自定义词")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkMuted)
                        }
                    } else {
                        ForEach(dictionary.terms, id: \.self) { term in
                            SettingsRowDivider()
                            SettingsRawRow(verticalPadding: 6) {
                                HStack(spacing: 8) {
                                    Text(term)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(KOKColor.ink)
                                    Spacer(minLength: 8)
                                    Button {
                                        dictionaryTermToDelete = term
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 12))
                                            .foregroundStyle(KOKColor.danger)
                                            .frame(width: 22, height: 22)
                                    }
                                    .buttonStyle(IconButtonStyle())
                                    .help("删除")
                                    .accessibilityLabel("删除 \(term)")
                                }
                            }
                        }
                    }
                }
            }
            SettingsNote("最多 \(VoiceDictionaryStore.maxTerms) 个词，保存在本机。")

            SettingsSectionHeader(
                "语音历史",
                hint: "仅存本机",
                actionTitle: "清空历史",
                actionIsDestructive: true,
                actionDisabled: history.entries.isEmpty
            ) {
                showingClearHistory = true
            }
            .id("voice-history")
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsRow("保留历史") {
                        Picker("", selection: $historyRetentionDays) {
                            ForEach(VoiceHistoryRetention.allCases) { retention in
                                Text(retention.title).tag(retention.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                        .accessibilityLabel("保留历史")
                        .onChange(of: historyRetentionDays) { _, _ in
                            history.pruneIfNeeded()
                        }
                    }

                    if history.entries.isEmpty {
                        SettingsRowDivider()
                        SettingsRawRow {
                            Text("还没有语音输入记录")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkMuted)
                        }
                    } else {
                        ForEach(history.entries) { entry in
                            SettingsRowDivider()
                            VoiceHistoryRow(entry: entry) {
                                historyEntryToDelete = entry
                            }
                        }
                    }
                }
            }
            SettingsNote("只保存最终文字、来源 App 和时间，不保存录音；超过保留时间会自动清理。")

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
        .onAppear { refreshMetrics() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshMetrics()
        }
        .confirmationDialog(
            "清空全部语音历史？",
            isPresented: $showingClearHistory,
            titleVisibility: .visible
        ) {
            Button("清空", role: .destructive) { history.clear() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删除本机记录，不可恢复。")
        }
        .alert(
            "删除词条「\(dictionaryTermToDelete ?? "")」？",
            isPresented: Binding(
                get: { dictionaryTermToDelete != nil },
                set: { if !$0 { dictionaryTermToDelete = nil } }
            ),
            presenting: dictionaryTermToDelete
        ) { term in
            Button("删除", role: .destructive) {
                dictionary.remove(term)
                dictionaryTermToDelete = nil
            }
            Button("取消", role: .cancel) { dictionaryTermToDelete = nil }
        } message: { _ in
            Text("之后识别和 AI 整理不再使用这个词，需要时可以重新添加。")
        }
        .alert(
            "删除这条语音记录？",
            isPresented: Binding(
                get: { historyEntryToDelete != nil },
                set: { if !$0 { historyEntryToDelete = nil } }
            ),
            presenting: historyEntryToDelete
        ) { entry in
            Button("删除", role: .destructive) {
                history.remove(entry)
                historyEntryToDelete = nil
            }
            Button("取消", role: .cancel) { historyEntryToDelete = nil }
        } message: { _ in
            Text("只从本机历史移除这一条，录音从未保存。")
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

    private var trimmedNewTerm: String {
        newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func addTerm() {
        guard dictionary.add(newTerm) else { return }
        newTerm = ""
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

private struct VoiceHistoryRow: View {
    let entry: VoiceHistoryEntry
    let onDelete: () -> Void
    @State private var copied = false
    @State private var copiedToken = 0

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(KOKColor.ink)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(entry.targetApp.isEmpty ? "未知 App" : entry.targetApp) · \(entry.createdAt.formatted(date: .numeric, time: .shortened))")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
            }

            Spacer(minLength: 8)

            Button {
                guard KOKClipboard.copy(entry.text) else { return }
                copied = true
                copiedToken += 1
                KOKAccessibility.announce("已复制")
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12))
                    .foregroundStyle(copied ? KOKColor.success : KOKColor.inkSecondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(IconButtonStyle())
            .help("复制")
            .accessibilityLabel(copied ? "已复制" : "复制")
            .kokAnimation(KOKMotion.state, value: copied)

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundStyle(KOKColor.danger)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(IconButtonStyle())
            .help("删除")
            .accessibilityLabel("删除这条记录")
        }
        .padding(.horizontal, KOKSettings.rowPaddingH)
        .padding(.vertical, KOKSettings.rowPaddingV)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: copiedToken) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}
