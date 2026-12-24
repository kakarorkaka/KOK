//
//  VoiceSettingsView.swift
//  KoK
//
//  设置 ▸ 语音：⌘3 语音提问、Fn 听写、AI 整理、个人词典和本地历史。
//
//  语音提问与「说话落字」的记忆和手感设置；通用页只留快捷键和系统权限。
//

import AppKit
import SwiftUI

struct VoiceSettingsTab: View {
    @AppStorage("voice_chat_auto_send") private var voiceChatAutoSend = true
    @AppStorage("voice_typing_fn_enabled") private var voiceTypingFnEnabled = true
    @AppStorage("voice_locale") private var voiceLocale = VoiceLocale.chinese.rawValue
    @AppStorage("voice_typing_fn_mode") private var voiceTypingFnMode = VoiceTypingController.FnMode.toggle.rawValue
    @AppStorage("voice_typing_polish") private var voiceTypingPolish = true
    @AppStorage(VoicePolishLevel.defaultsKey) private var polishLevelRaw = VoicePolishLevel.standard.rawValue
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

    @State private var newTerm = ""
    @State private var axTrusted = false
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
        case .builtinHyASR: return "KoK 内置 · WebSocket 实时流式"
        case .tencentHyASR: return "腾讯云 · WebSocket 实时流式"
        }
    }

    private var tencentHyASRConfigured: Bool {
        !tencentAppID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !tencentSecretID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !tencentSecretKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        SettingsPage("语音", subtitle: "语音提问、听写、AI 整理与本地历史") {
            SettingsSectionHeader("语音提问", hint: "按住 ⌘3 说话")
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsToggleRow(
                        "识别后直接发送",
                        subtitle: "松手后直接发出，不再停下来确认",
                        isOn: $voiceChatAutoSend
                    )
                }
            }
            SettingsNote("关闭后，识别结果会先放进输入框，可修改后按 ↩ 发送。打开会更快，但识别错了会直接发出去。录音最长 60 秒。")

            SettingsSectionHeader(
                "听写",
                hint: usingCloudHyASR ? "腾讯云实时识别，录音会上传" : "语音识别在本机完成"
            )
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsToggleRow("使用 Fn 键听写", isOn: $voiceTypingFnEnabled)
                    .onChange(of: voiceTypingFnEnabled) { _, newValue in
                        FunctionKeyMonitor.shared.setEnabled(newValue)
                    }

                    if voiceTypingFnEnabled {
                        SettingsRowDivider()
                        SettingsRow("Fn 触发方式") {
                            Picker("", selection: $voiceTypingFnMode) {
                                ForEach(VoiceTypingController.FnMode.allCases) { mode in
                                    Text(mode.title).tag(mode.rawValue)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 210)
                            .accessibilityLabel("Fn 触发方式")
                        }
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

                    SettingsRowDivider()
                    SettingsRow(
                        "识别引擎",
                        subtitle: recognitionEngineSubtitle
                    ) {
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

                    SettingsRowDivider()
                    SettingsToggleRow("语音输入后 AI 整理", isOn: $voiceTypingPolish)

                    if voiceTypingPolish {
                        SettingsRowDivider()
                        SettingsRow("整理力度", subtitle: VoicePolishLevel(rawValue: polishLevelRaw)?.detail ?? VoicePolishLevel.standard.detail) {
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

                        SettingsRowDivider()
                        SettingsToggleRow("按目标 App 调整语气", isOn: $voiceTypingAppTone)

                        SettingsRowDivider()
                        SettingsRow("语音整理模型") {
                            if engineManager.chatEngines.isEmpty {
                                Text("先添加对话引擎")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(KOKColor.inkSecondary)
                            } else {
                                Picker("", selection: Binding<UUID?>(
                                    get: { engineManager.voiceCleanupEngineId },
                                    set: { id in engineManager.selectVoiceCleanupEngine(id: id) }
                                )) {
                                    Section {
                                        Text("跟随当前对话引擎").tag(UUID?.none)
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
                        SettingsToggleRow("语音整理关闭思考模式（更快/更省）", isOn: $disableThinking)
                    }

                    SettingsRowDivider()
                    SettingsPermissionRow(
                        title: "辅助功能（直接插入需要）",
                        granted: axTrusted
                    ) {
                        Permissions.grantAccessibility()
                        refreshAccessibility()
                    }
                }
            }
            .kokAnimation(KOKMotion.layout, value: voiceTypingPolish)
            .kokAnimation(KOKMotion.layout, value: voiceTypingFnEnabled)
            .kokAnimation(KOKMotion.layout, value: usingCloudHyASR)
            SettingsNote("Fn 默认点按一次开始、再点一次结束，可在上面改成按住说话。使用 Fn 时，系统「按下 Fn 键时」应设为「不执行任何操作」，否则可能同时弹出 emoji 或切换输入法。macOS 26 上优先使用 SpeechAnalyzer，较旧系统或模型尚未就绪时回落到 SFSpeechRecognizer；切换语言后首次使用会先准备模型。语音整理模型可单独固定；关闭思考目前只对 DeepSeek 官方 API 生效。")
            SettingsNote("整理力度越高，改写越多；每次整理都会在本地校验数字、时间、术语和语言，发现遗漏或改写会尝试自动修复，修不回来就插入原始转写。")

            if usingCloudHyASR {
                SettingsSectionHeader(
                    usingCustomTencentCredentials ? "腾讯云混元 ASR 3.0" : "KoK 内置混元 ASR 3.0",
                    hint: usingCustomTencentCredentials ? "WebSocket 实时流式" : "免配置 · 音频直连腾讯云"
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
                    SettingsNote("使用自己的腾讯云凭证：需要在腾讯云语音识别控制台开通 Hy-ASR，并给当前子账号授予 QcloudASRFullAccess；大模型 2.0 按量计费，具体见腾讯云账单。")
                    if !tencentHyASRConfigured {
                        SettingsNote("还没有填完整的腾讯云凭证；开始语音输入时会失败并提示。")
                    }
                } else {
                    SettingsNote("免配置：用安装 UUID 向 api.openvoice.top 换取一个短时有效的签名 URL，再由这台 Mac 直连腾讯云。音频不经过 api.openvoice.top；中转只负责签名和设备每日限额。")
                }
                SettingsNote("选混元 ASR 后，录音会直接发到腾讯云语音识别；不想上传时切回「系统（本机）」。个人词典和引擎名会作为临时热词一起传给腾讯云。")
            }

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
            SettingsNote("最多 \(VoiceDictionaryStore.maxTerms) 个词，保存在本机。它们会同时进入语音识别提示和 AI 整理提示词，帮助保住人名、缩写和术语的拼写。")

            SettingsSectionHeader(
                "历史",
                hint: "仅存本机",
                actionTitle: "清空历史",
                actionIsDestructive: true,
                actionDisabled: history.entries.isEmpty
            ) {
                showingClearHistory = true
            }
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
            SettingsNote("只保存最终文字、来源 App 和时间，不保存录音；全部在本机。超过保留时间会自动清理。清除后不可恢复。")

            SettingsSectionHeader("性能与用量", hint: "最近 30 天")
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
            SettingsNote("只记录耗时、token 数、目标 App、模型和结果，不记录转写文字；全部在本机。成本按 provider 价格另算；默认 30 天。")
        }
        .onAppear {
            refreshAccessibility()
            FunctionKeyMonitor.shared.ensureRunningIfEnabled()
            refreshMetrics()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAccessibility()
            FunctionKeyMonitor.shared.ensureRunningIfEnabled()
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

    private func refreshAccessibility() {
        axTrusted = Permissions.accessibilityTrusted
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
