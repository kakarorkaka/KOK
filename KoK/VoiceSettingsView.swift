//
//  VoiceSettingsView.swift
//  KoK
//
//  设置 ▸ 语音：Fn 听写、AI 整理、个人词典和本地历史。
//
//  这些都是「说话落字」这条线的记忆和手感设置；通用页只留快捷键和系统权限。
//

import AppKit
import SwiftUI

struct VoiceSettingsTab: View {
    @AppStorage("voice_typing_fn_enabled") private var voiceTypingFnEnabled = true
    @AppStorage("voice_locale") private var voiceLocale = VoiceLocale.chinese.rawValue
    @AppStorage("voice_typing_fn_mode") private var voiceTypingFnMode = VoiceTypingController.FnMode.toggle.rawValue
    @AppStorage("voice_typing_polish") private var voiceTypingPolish = true
    @AppStorage("voice_typing_app_tone") private var voiceTypingAppTone = true
    @AppStorage("voice_typing_disable_thinking") private var disableThinking = true
    @AppStorage("voice_history_retention_days") private var historyRetentionDays = VoiceHistoryStore.defaultRetentionDays

    @ObservedObject private var dictionary = VoiceDictionaryStore.shared
    @ObservedObject private var history = VoiceHistoryStore.shared
    @ObservedObject private var engineManager = EngineManager.shared

    @State private var newTerm = ""
    @State private var axTrusted = false
    @State private var showingClearHistory = false
    @State private var metricsSummary: VoiceMetricsSummary?

    var body: some View {
        Form {
            Section {
                Toggle("使用 Fn 键听写", isOn: $voiceTypingFnEnabled)
                    .onChange(of: voiceTypingFnEnabled) { _, newValue in
                        FunctionKeyMonitor.shared.setEnabled(newValue)
                    }

                Picker("Fn 触发方式", selection: $voiceTypingFnMode) {
                    ForEach(VoiceTypingController.FnMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(!voiceTypingFnEnabled)

                Picker("识别语言", selection: $voiceLocale) {
                    ForEach(VoiceLocale.allCases) { locale in
                        Text(locale.title).tag(locale.rawValue)
                    }
                }
                .onChange(of: voiceLocale) { _, newValue in
                    VoiceInputService.prewarmVoiceModel(localeIdentifier: newValue)
                }

                LabeledContent("识别引擎") {
                    Text(VoiceInputService.preferredVoiceEngineDescription)
                        .foregroundStyle(KOKColor.inkSecondary)
                }

                Toggle("语音输入后 AI 整理", isOn: $voiceTypingPolish)
                Toggle("按目标 App 调整语气", isOn: $voiceTypingAppTone)
                    .disabled(!voiceTypingPolish)

                LabeledContent("语音整理模型") {
                    if engineManager.chatEngines.isEmpty {
                        Text("先添加对话引擎")
                            .foregroundStyle(KOKColor.inkSecondary)
                    } else {
                        Menu {
                            Button {
                                engineManager.selectVoiceCleanupEngine(id: nil)
                            } label: {
                                if engineManager.voiceCleanupEngineId == nil {
                                    Label("跟随当前对话引擎", systemImage: "checkmark")
                                } else {
                                    Text("跟随当前对话引擎")
                                }
                            }

                            Divider()

                            EngineMenuContent(
                                groups: engineManager.engineGroups(chatOnly: true),
                                selectedId: engineManager.voiceCleanupEngineId
                            ) { id in
                                engineManager.selectVoiceCleanupEngine(id: id)
                            }
                        } label: {
                            Text(engineManager.voiceCleanupEngine?.name ?? "未选择")
                        }
                        .disabled(!voiceTypingPolish)
                    }
                }

                Toggle("语音整理关闭思考模式（更快/更省）", isOn: $disableThinking)
                    .disabled(!voiceTypingPolish)

                HStack(spacing: 8) {
                    Label(
                        axTrusted ? "辅助功能：已授权" : "辅助功能：未授权（直接插入需要）",
                        systemImage: axTrusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(axTrusted ? KOKColor.success : KOKColor.warning)

                    Spacer()

                    if !axTrusted {
                        Button("去授权") {
                            Permissions.grantAccessibility()
                            refreshAccessibility()
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Text("听写")
            } footer: {
                SettingsFooter("Fn 默认点按一次开始、再点一次结束；⌥V 仍然是按住说话。使用 Fn 时，系统「按下 Fn 键时」应设为「不执行任何操作」，否则可能同时弹出 emoji 或切换输入法。macOS 26 上优先使用 SpeechAnalyzer，较旧系统或模型尚未就绪时回落到 SFSpeechRecognizer；切换语言后首次使用会先准备模型。语音整理模型可单独固定；关闭思考目前只对 DeepSeek 官方 API 生效。")
            }

            Section {
                HStack(spacing: 8) {
                    TextField("人名、项目名、术语…", text: $newTerm)
                        .onSubmit(addTerm)
                    Button("添加") { addTerm() }
                        .disabled(trimmedNewTerm.isEmpty || dictionary.terms.count >= VoiceDictionaryStore.maxTerms)
                }

                if dictionary.terms.isEmpty {
                    Text("还没有自定义词")
                        .font(.caption)
                        .foregroundStyle(KOKColor.inkSecondary)
                } else {
                    ForEach(dictionary.terms, id: \.self) { term in
                        HStack {
                            Text(term)
                            Spacer()
                            Button(role: .destructive) {
                                dictionary.remove(term)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("删除")
                        }
                    }
                }
            } header: {
                Text("个人词典")
            } footer: {
                SettingsFooter("最多 \(VoiceDictionaryStore.maxTerms) 个词，保存在本机。它们会同时进入语音识别提示和 AI 整理提示词，帮助保住人名、缩写和术语的拼写。")
            }

            Section {
                Picker("保留历史", selection: $historyRetentionDays) {
                    ForEach(VoiceHistoryRetention.allCases) { retention in
                        Text(retention.title).tag(retention.rawValue)
                    }
                }
                .onChange(of: historyRetentionDays) { _, _ in
                    history.pruneIfNeeded()
                }

                if history.entries.isEmpty {
                    Text("还没有语音输入记录")
                        .font(.caption)
                        .foregroundStyle(KOKColor.inkSecondary)
                } else {
                    ForEach(history.entries) { entry in
                        VoiceHistoryRow(entry: entry) {
                            history.remove(entry)
                        }
                    }
                }

                Button("清空历史", role: .destructive) {
                    showingClearHistory = true
                }
                .disabled(history.entries.isEmpty)
            } header: {
                Text("历史")
            } footer: {
                SettingsFooter("只保存最终文字、来源 App 和时间，不保存录音；全部在本机。超过保留时间会自动清理。清除后不可恢复。")
            }

            Section {
                if let summary = metricsSummary, summary.count > 0 {
                    LabeledContent("最近 30 天") {
                        Text("\(summary.count) 次")
                    }
                    LabeledContent("插入成功 / 回退") {
                        Text("\(summary.insertedCount) / \(summary.fallbackCount)")
                    }
                    LabeledContent("输入 / 输出 tokens") {
                        Text("\(summary.inputTokens) / \(summary.outputTokens)")
                    }
                    if summary.cachedInputTokens > 0 || summary.reasoningTokens > 0 {
                        LabeledContent("缓存输入 / 思考 tokens") {
                            Text("\(summary.cachedInputTokens) / \(summary.reasoningTokens)")
                        }
                    }
                    LabeledContent("总延迟 P50 / P95") {
                        Text("\(formatLatency(summary.totalLatencyP50)) / \(formatLatency(summary.totalLatencyP95))")
                    }
                    LabeledContent("转写 / AI 整理 P50") {
                        Text("\(formatLatency(summary.sttLatencyP50)) / \(formatLatency(summary.llmLatencyP50))")
                    }
                    LabeledContent("AI 整理生效") {
                        Text("\(summary.aiAppliedCount) / \(summary.usedAICount)")
                    }
                } else {
                    Text("还没有性能数据，用几次语音输入后回来查看")
                        .font(.caption)
                        .foregroundStyle(KOKColor.inkSecondary)
                }
            } header: {
                Text("性能与用量")
            } footer: {
                SettingsFooter("只记录耗时、token 数、目标 App、模型和结果，不记录转写文字；全部在本机。成本按 provider 价格另算；默认 30 天。")
            }
        }
        .formStyle(.grouped)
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

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.text)
                    .font(.system(size: 12))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(entry.targetApp.isEmpty ? "未知 App" : entry.targetApp) · \(entry.createdAt.formatted(date: .numeric, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(KOKColor.inkSecondary)
            }

            Spacer(minLength: 8)

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.text, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("复制")

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("删除")
        }
    }
}
