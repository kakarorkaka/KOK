//
//  PersonalSettingsView.swift
//  KoK
//
//  设置 ▸ 历史与词典
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 「我的数据」分组：最近语音、个人词典、保存与清理、语音足迹。
/// 历史与词典放在前面，避免语音足迹把两个主要入口推到首屏之外。
/// 设置页直接内嵌它，所以这里不再自带页头。
struct PersonalSectionsView: View {
    @AppStorage("voice_history_retention_days") private var historyRetentionDays = VoiceHistoryStore.defaultRetentionDays
    @AppStorage("keep_conversation") private var keepConversation = false

    @ObservedObject private var dictionary = VoiceDictionaryStore.shared
    @ObservedObject private var history = VoiceHistoryStore.shared

    @State private var stats = OverviewStats.empty()
    @State private var newTerm = ""
    @State private var showingClearHistory = false
    @State private var dictionaryTermToDelete: String?
    @State private var historyEntryToDelete: VoiceHistoryEntry?
    @State private var confirmingDisableKeepConversation = false
    @State private var showingAllHistory = false
    @State private var showingAllDictionary = false
    @State private var historyKeyword = ""
    @State private var dictionaryKeyword = ""
    @State private var confirmingDeleteFilteredHistory = false
    @State private var historyTargetsToDelete: [VoiceHistoryEntry] = []
    @State private var confirmingDeleteFilteredDictionary = false
    @State private var dictionaryTargetsToDelete: [String] = []
    @State private var exportFeedback: String?

    private let collapsedHistoryCount = 5
    private let collapsedDictionaryCount = 5

    private var isFilteringHistory: Bool {
        PersonalSearch.hasQuery(historyKeyword)
    }

    private var isFilteringDictionary: Bool {
        PersonalSearch.hasQuery(dictionaryKeyword)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            historySection
            dictionarySection
            storageSection
            footprintSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { refreshStats() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStats()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refreshStats()
        }
        .onChange(of: history.entries.isEmpty) { _, isEmpty in
            guard isEmpty else { return }
            historyKeyword = ""
            showingAllHistory = false
        }
        .onChange(of: dictionary.terms.isEmpty) { _, isEmpty in
            guard isEmpty else { return }
            dictionaryKeyword = ""
            showingAllDictionary = false
        }
        .confirmationDialog(
            "删除筛选出的 \(historyTargetsToDelete.count) 条语音记录？",
            isPresented: $confirmingDeleteFilteredHistory,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                let targets = historyTargetsToDelete
                historyTargetsToDelete = []
                history.remove(targets)
                historyKeyword = ""
                KOKAccessibility.announce("已删除 \(targets.count) 条语音记录")
            }
            Button("取消", role: .cancel) { historyTargetsToDelete = [] }
        } message: {
            Text("仅删除本机记录，无法恢复。")
        }
        .confirmationDialog(
            "删除筛选出的 \(dictionaryTargetsToDelete.count) 个词条？",
            isPresented: $confirmingDeleteFilteredDictionary,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                let targets = dictionaryTargetsToDelete
                dictionaryTargetsToDelete = []
                guard !targets.isEmpty else { return }
                dictionary.removeExactTerms(targets)
                dictionaryKeyword = ""
                KOKAccessibility.announce("已删除 \(targets.count) 个词")
            }
            Button("取消", role: .cancel) { dictionaryTargetsToDelete = [] }
        } message: {
            Text("语音识别和文本处理将不再使用这些词条。删除后无法恢复。")
        }
        .confirmationDialog(
            "清空全部语音历史？",
            isPresented: $showingClearHistory,
            titleVisibility: .visible
        ) {
            Button("清空", role: .destructive) { history.clear() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅删除本机记录，无法恢复。")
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
            Text("语音识别和文本处理将不再使用此词条。")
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
            Text("仅删除本机记录，无法恢复。")
        }
        .alert("关闭并删除已保存的对话？", isPresented: $confirmingDisableKeepConversation) {
            Button("关闭并删除", role: .destructive) {
                keepConversation = false
                ConversationStore.shared.delete()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机对话存档将被删除，之后不再保存或恢复对话。")
        }
    }

    // MARK: - 最近语音

    private var historySection: some View {
        let filteredHistoryEntries = PersonalSearch.history(history.entries, matching: historyKeyword)
        let visibleHistoryEntries = showingAllHistory ? filteredHistoryEntries : Array(filteredHistoryEntries.prefix(collapsedHistoryCount))
        let count = history.entries.count
        let historyCountHint = count == 0 ? nil : (isFilteringHistory ? "\(filteredHistoryEntries.count) / \(count) 条" : "\(count) 条")
        return VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader(
                "最近语音",
                hint: historyCountHint,
                actionTitle: isFilteringHistory ? nil : "清空历史",
                actionIsDestructive: true,
                actionDisabled: history.entries.isEmpty
            ) {
                showingClearHistory = true
            }

            SettingsCard {
                if history.entries.isEmpty {
                    SettingsRawRow {
                        Text(historyRetentionDays == 0
                             ? "语音历史已关闭"
                             : "暂无语音记录")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkMuted)
                    }
                } else {
                    VStack(spacing: 0) {
                        SettingsRawRow {
                            PersonalSearchField(
                                placeholder: "搜索文字或来源 App（空格分隔多词）",
                                text: $historyKeyword,
                                accessibilityLabel: "搜索语音记录",
                                clearLabel: "清除语音记录搜索"
                            )
                        }

                        SettingsRowDivider()
                        SettingsRawRow(verticalPadding: 8) {
                            HStack(spacing: 10) {
                                Button {
                                    copyHistory(filteredHistoryEntries)
                                } label: {
                                    Label(isFilteringHistory ? "复制结果" : "复制全部", systemImage: "doc.on.doc")
                                        .fontWeight(.regular)
                                }
                                .buttonStyle(KOKLinkButtonStyle())
                                .disabled(filteredHistoryEntries.isEmpty)

                                Button {
                                    exportHistoryToFile(filteredHistoryEntries)
                                } label: {
                                    Label(isFilteringHistory ? "导出结果…" : "导出全部…", systemImage: "square.and.arrow.down")
                                        .fontWeight(.regular)
                                }
                                .buttonStyle(KOKLinkButtonStyle())
                                .disabled(filteredHistoryEntries.isEmpty)

                                Spacer(minLength: 0)

                                if isFilteringHistory && !filteredHistoryEntries.isEmpty {
                                    Button {
                                        // 确认框绑定点击时的快照，不随后续筛选或新增记录改变目标。
                                        historyTargetsToDelete = filteredHistoryEntries
                                        confirmingDeleteFilteredHistory = true
                                    } label: {
                                        Label("删除这 \(filteredHistoryEntries.count) 条", systemImage: "trash")
                                            .fontWeight(.regular)
                                    }
                                    .buttonStyle(KOKLinkButtonStyle(color: KOKColor.danger))
                                }
                            }
                        }

                        if isFilteringHistory && filteredHistoryEntries.isEmpty {
                            SettingsRowDivider()
                            searchEmptyRow(
                                title: "没有找到匹配的语音记录",
                                detail: "多个关键词需全部匹配；可试试减少关键词，或清除搜索。"
                            ) {
                                historyKeyword = ""
                            }
                        }

                        // 行操作持有完整条目；删除时由 store 按 entry.id 定位，不依赖筛选后的位置。
                        ForEach(visibleHistoryEntries, id: \.id) { entry in
                            SettingsRowDivider()
                            VoiceHistoryRow(entry: entry) {
                                historyEntryToDelete = entry
                            }
                        }

                        if filteredHistoryEntries.count > collapsedHistoryCount {
                            SettingsRowDivider()
                            SettingsRawRow(verticalPadding: 8) {
                                Button {
                                    showingAllHistory.toggle()
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(showingAllHistory
                                             ? "收起"
                                             : "显示全部 \(filteredHistoryEntries.count) 条")
                                        Image(systemName: showingAllHistory ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 9, weight: .regular))
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(KOKLinkButtonStyle())
                            }
                        }
                    }
                }
            }
            SettingsNote("本机仅保存最终文字、来源 App 和时间，不保存录音。导出时不上传。")
        }
    }

    // MARK: - 个人词典

    private var dictionarySection: some View {
        let filteredDictionaryTerms = PersonalSearch.dictionary(dictionary.terms, matching: dictionaryKeyword)
        let visibleDictionaryTerms = showingAllDictionary ? filteredDictionaryTerms : Array(filteredDictionaryTerms.prefix(collapsedDictionaryCount))
        let count = dictionary.terms.count
        let dictionaryCountHint = isFilteringDictionary ? "\(filteredDictionaryTerms.count) / \(count) 个" : "\(count) 个 · 本机保存"
        return VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("个人词典", hint: dictionaryCountHint)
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
                                    .fontWeight(.regular)
                            }
                            .buttonStyle(KOKSubtleButtonStyle())
                            .disabled(trimmedNewTerm.isEmpty || dictionary.terms.count >= VoiceDictionaryStore.maxTerms)
                        }
                    }

                    if !dictionary.terms.isEmpty {
                        SettingsRowDivider()
                        SettingsRawRow {
                            PersonalSearchField(
                                placeholder: "搜索词条（空格分隔多词）",
                                text: $dictionaryKeyword,
                                accessibilityLabel: "搜索词条",
                                clearLabel: "清除词条搜索"
                            )
                        }

                        SettingsRowDivider()
                        SettingsRawRow(verticalPadding: 8) {
                            HStack(spacing: 10) {
                                Button {
                                    importDictionaryFromClipboard()
                                } label: {
                                    Label("从剪贴板导入", systemImage: "doc.on.clipboard")
                                        .fontWeight(.regular)
                                }
                                .buttonStyle(KOKLinkButtonStyle())

                                Button {
                                    copyDictionary(filteredDictionaryTerms)
                                } label: {
                                    Label(isFilteringDictionary ? "复制结果" : "复制全部", systemImage: "doc.on.doc")
                                        .fontWeight(.regular)
                                }
                                .buttonStyle(KOKLinkButtonStyle())
                                .disabled(filteredDictionaryTerms.isEmpty)

                                Spacer(minLength: 0)

                                if isFilteringDictionary && !filteredDictionaryTerms.isEmpty {
                                    Button {
                                        // 确认框固定点击时的原始词条及写法，不删除折叠后的字符串。
                                        dictionaryTargetsToDelete = filteredDictionaryTerms
                                        confirmingDeleteFilteredDictionary = true
                                    } label: {
                                        Label("删除这 \(filteredDictionaryTerms.count) 个", systemImage: "trash")
                                            .fontWeight(.regular)
                                    }
                                    .buttonStyle(KOKLinkButtonStyle(color: KOKColor.danger))
                                }
                            }
                        }
                    }

                    SettingsRowDivider()
                    SettingsToggleRow(
                        "翻译、提问与听写整理",
                        subtitle: "仅向模型发送文本中出现的词条，最多 \(VoiceDictionaryStore.promptTermLimit) 个。",
                        isOn: $dictionary.appliesToText
                    )
                    SettingsRowDivider()
                    SettingsToggleRow(
                        "语音识别",
                        subtitle: "识别前向所选服务发送前 \(VoiceDictionaryStore.speechTermLimit) 个词条，包括未说出的词。",
                        isOn: $dictionary.appliesToSpeech
                    )

                    if dictionary.terms.isEmpty {
                        SettingsRowDivider()
                        SettingsRawRow {
                            HStack {
                                Text("暂无词条")
                                    .font(KOKType.caption)
                                    .foregroundStyle(KOKColor.inkMuted)
                                Spacer()
                                Button("从剪贴板导入", action: importDictionaryFromClipboard)
                                    .buttonStyle(KOKLinkButtonStyle())
                            }
                        }
                    } else {
                        if isFilteringDictionary && filteredDictionaryTerms.isEmpty {
                            SettingsRowDivider()
                            searchEmptyRow(
                                title: "没有找到匹配的词条",
                                detail: "多个关键词需全部匹配；可试试减少关键词，或清除搜索。"
                            ) {
                                dictionaryKeyword = ""
                            }
                        }

                        // 词典行以原始词条的精确字符串为 id；单条删除同样传回该原始词条。
                        ForEach(visibleDictionaryTerms, id: \.self) { term in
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

                        if filteredDictionaryTerms.count > collapsedDictionaryCount {
                            SettingsRowDivider()
                            SettingsRawRow(verticalPadding: 8) {
                                Button {
                                    showingAllDictionary.toggle()
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(showingAllDictionary
                                             ? "收起"
                                             : "显示全部 \(filteredDictionaryTerms.count) 个词")
                                        Image(systemName: showingAllDictionary ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 9, weight: .regular))
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(KOKLinkButtonStyle())
                            }
                        }
                    }
                }
            }
            SettingsNote("最多 \(VoiceDictionaryStore.maxTerms) 个词。导入时每行一词，自动去重。")
        }
    }

    // MARK: - 保存与清理

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("保存与清理")
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsRow("语音历史保留期限", subtitle: "自动删除超期记录") {
                        Picker("", selection: $historyRetentionDays) {
                            ForEach(VoiceHistoryRetention.allCases) { retention in
                                Text(retention.title).tag(retention.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                        .accessibilityLabel("语音历史保留期限")
                        .onChange(of: historyRetentionDays) { _, _ in
                            history.pruneIfNeeded()
                        }
                    }
                    SettingsRowDivider()
                    SettingsToggleRow(
                        "退出后保留当前对话",
                        subtitle: "仅存本机，下次启动时恢复，不保存截图和参考图。",
                        isOn: keepConversationBinding
                    )
                }
            }
            SettingsNote("「新对话」会清空当前对话，6 秒内可撤销。")
        }
    }

    private var keepConversationBinding: Binding<Bool> {
        Binding(
            get: { keepConversation },
            set: { newValue in
                guard !newValue else {
                    keepConversation = true
                    return
                }
                if FileManager.default.fileExists(atPath: ConversationStore.shared.storedURL.path) {
                    confirmingDisableKeepConversation = true
                } else {
                    keepConversation = false
                    ConversationStore.shared.delete()
                }
            }
        )
    }

    // MARK: - 语音足迹

    private var footprintSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("语音足迹", hint: "最近 28 周")
            VoiceFootprintCard(stats: stats)
            SettingsNote("使用次数仅在本机统计，不含转写文字。")
        }
    }

    private func refreshStats() {
        stats = OverviewStats.compute(
            now: Date(),
            voiceEvents: VoiceMetricsStore.shared.loadEvents(),
            translationTimestamps: []
        )
    }

    private var trimmedNewTerm: String {
        newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func addTerm() {
        guard dictionary.add(newTerm) else { return }
        newTerm = ""
    }

    // MARK: - 搜索

    private func searchEmptyRow(
        title: String,
        detail: String,
        onClear: @escaping () -> Void
    ) -> some View {
        SettingsRawRow(verticalPadding: 11) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.inkSecondary)
                    Text(detail)
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("清除搜索", action: onClear)
                    .buttonStyle(KOKLinkButtonStyle())
                    .fixedSize()
            }
        }
    }

    // MARK: - 导入 / 导出 / 批量

    private func copyHistory(_ filteredHistoryEntries: [VoiceHistoryEntry]) {
        let text = VoiceHistoryStore.formatExport(filteredHistoryEntries)
        guard !text.isEmpty, KOKClipboard.copy(text) else { return }
        KOKAccessibility.announce("已复制 \(filteredHistoryEntries.count) 条语音记录")
    }

    private func copyDictionary(_ terms: [String]) {
        guard !terms.isEmpty, KOKClipboard.copy(terms.joined(separator: "\n")) else { return }
        KOKAccessibility.announce("已复制 \(terms.count) 个词条")
    }

    private func importDictionaryFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            KOKAccessibility.announce("剪贴板里没有文字")
            return
        }
        let added = dictionary.importText(text)
        KOKAccessibility.announce(added > 0 ? "已导入 \(added) 个词" : "没有新增词条")
    }

    private func exportHistoryToFile(_ filteredHistoryEntries: [VoiceHistoryEntry]) {
        let text = VoiceHistoryStore.formatExport(filteredHistoryEntries)
        guard !text.isEmpty else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "KoK-语音历史.txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                KOKAccessibility.announce("已导出到文件")
            } catch {
                Diagnostics.log("personal: 导出语音历史失败 \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - 个人页搜索框

/// 与设置输入框同一高度和焦点环，额外提供放大镜、独立清除按钮与本机搜索说明。
struct PersonalSearchField: View {
    let placeholder: String
    @Binding var text: String
    let accessibilityLabel: String
    let clearLabel: String

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(KOKColor.inkMuted)
                .accessibilityHidden(true)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(KOKColor.ink)
                .focused($isFocused)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityHint("多个关键词用空格分隔，需全部匹配。搜索仅在本机进行。")

            if !text.isEmpty {
                Button(action: clear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(KOKColor.inkMuted)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(IconButtonStyle())
                .help(clearLabel)
                .accessibilityLabel(clearLabel)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, text.isEmpty ? 10 : 3)
        .frame(height: 30)
        .background(
            KOKColor.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    isFocused ? KOKAccent.strong : KOKColor.hairline,
                    lineWidth: isFocused ? 2 : 1
                )
        )
        .help("多个关键词用空格分隔，需全部匹配")
        .kokAnimation(KOKMotion.feedback, value: isFocused)
    }

    private func clear() {
        guard !text.isEmpty else { return }
        text = ""
        isFocused = true
    }
}

// MARK: - 语音历史行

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
                ActionPanelController.shared.offer(entry.text, source: "语音记录")
            } label: {
                Image(systemName: "bolt.horizontal.circle").frame(width: 24, height: 24)
            }
            .buttonStyle(IconButtonStyle()).help("用动作处理这条语音记录").accessibilityLabel("用动作处理这条语音记录")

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

// MARK: - 活跃热力图

private struct VoiceFootprintCard: View {
    let stats: OverviewStats

    private let cellSize: CGFloat = 14
    private let cellSpacing: CGFloat = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                streakStat(value: "\(stats.activeDays)", label: "活跃天数")
                streakStat(value: "\(stats.currentStreak)", label: "当前连续")
                streakStat(value: "\(stats.longestStreak)", label: "最长连续")
                Spacer(minLength: 0)
            }

            grid

            HStack {
                Text(stats.startMonthLabel)
                Spacer()
                Text(stats.endMonthLabel)
            }
            .font(.system(size: 9))
            .foregroundStyle(KOKColor.inkMuted)

            HStack(spacing: 4) {
                Text("少")
                    .font(.system(size: 9))
                    .foregroundStyle(KOKColor.inkMuted)
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(levelColor(level))
                        .frame(width: 9, height: 9)
                }
                Text("多")
                    .font(.system(size: 9))
                    .foregroundStyle(KOKColor.inkMuted)
                Spacer()
            }
        }
        .padding(18)
        .settingsCard()
    }

    private var grid: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(spacing: cellSpacing) {
                ForEach(stats.weekdayLabels.indices, id: \.self) { index in
                    Text(stats.weekdayLabels[index])
                        .font(.system(size: 9))
                        .foregroundStyle(KOKColor.inkMuted)
                        .frame(width: 16, height: cellSize, alignment: .leading)
                }
            }

            HStack(spacing: cellSpacing) {
                ForEach(Array(columns.enumerated()), id: \.offset) { _, week in
                    VStack(spacing: cellSpacing) {
                        ForEach(week) { day in
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(dayColor(day))
                                .frame(width: cellSize, height: cellSize)
                                .help(helpText(for: day))
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "语音足迹热力图，最近 \(stats.weeks) 周，共 \(stats.activeDays) 天有记录，当前连续 \(stats.currentStreak) 天，最长连续 \(stats.longestStreak) 天"
        )
    }

    private var columns: [[OverviewStats.Day]] {
        stride(from: 0, to: stats.days.count, by: 7).map { start in
            Array(stats.days[start..<min(start + 7, stats.days.count)])
        }
    }

    private func streakStat(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(KOKColor.ink)
                    .monospacedDigit()
                Text("天")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(KOKColor.inkSecondary)
            }
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(KOKColor.inkMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dayColor(_ day: OverviewStats.Day) -> Color {
        if day.isFuture {
            return Color.primary.opacity(0.03)
        }
        guard day.count > 0 else { return Color.primary.opacity(0.075) }
        return levelColor(intensity(day.count))
    }

    private func levelColor(_ level: Int) -> Color {
        switch level {
        case 1: return KOKAccent.base.opacity(0.25)
        case 2: return KOKAccent.base.opacity(0.45)
        case 3: return KOKAccent.base.opacity(0.67)
        case 4: return KOKAccent.base.opacity(0.88)
        default: return Color.primary.opacity(0.075)
        }
    }

    private func intensity(_ count: Int) -> Int {
        guard stats.maxDayCount > 0 else { return 1 }
        let scaled = Double(count) / Double(stats.maxDayCount)
        return min(4, max(1, Int(ceil(scaled * 4))))
    }

    private func helpText(for day: OverviewStats.Day) -> String {
        if day.isFuture {
            return "未来"
        }
        let dateText = day.date.formatted(date: .abbreviated, time: .omitted)
        return day.count > 0
            ? "\(dateText) · \(day.count) 次语音输入"
            : "\(dateText) · 无语音输入"
    }
}
