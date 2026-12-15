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
    @AppStorage("voice_typing_fn_mode") private var voiceTypingFnMode = VoiceTypingController.FnMode.toggle.rawValue
    @AppStorage("voice_typing_polish") private var voiceTypingPolish = true
    @AppStorage("voice_typing_app_tone") private var voiceTypingAppTone = true
    @AppStorage("voice_history_retention_days") private var historyRetentionDays = VoiceHistoryStore.defaultRetentionDays

    @ObservedObject private var dictionary = VoiceDictionaryStore.shared
    @ObservedObject private var history = VoiceHistoryStore.shared

    @State private var newTerm = ""
    @State private var axTrusted = false
    @State private var showingClearHistory = false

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

                Toggle("语音输入后 AI 整理", isOn: $voiceTypingPolish)
                Toggle("按目标 App 调整语气", isOn: $voiceTypingAppTone)
                    .disabled(!voiceTypingPolish)

                HStack(spacing: 8) {
                    Label(
                        axTrusted ? "辅助功能：已授权" : "辅助功能：未授权（直接插入需要）",
                        systemImage: axTrusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundColor(axTrusted ? .green : .orange)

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
                SettingsFooter("Fn 默认点按一次开始、再点一次结束；⌥V 仍然是按住说话。使用 Fn 时，系统「按下 Fn 键时」应设为「不执行任何操作」，否则可能同时弹出 emoji 或切换输入法。AI 整理使用当前对话引擎，关闭后直接插入原始转写。")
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
                        .foregroundColor(.secondary)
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
                        .foregroundColor(.secondary)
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
        }
        .formStyle(.grouped)
        .onAppear {
            refreshAccessibility()
            FunctionKeyMonitor.shared.ensureRunningIfEnabled()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAccessibility()
            FunctionKeyMonitor.shared.ensureRunningIfEnabled()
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
                    .foregroundColor(.secondary)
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
