//
//  PersonalSettingsView.swift
//  KoK
//
//  设置 ▸ 个人：我的语音、词典、本机保存和数据回顾。
//  统计不是独立的“用量”页；它只作为最后的使用记录，不重复设置入口。
//

import AppKit
import SwiftUI

struct PersonalSettingsTab: View {
    @AppStorage("voice_history_retention_days") private var historyRetentionDays = VoiceHistoryStore.defaultRetentionDays
    @AppStorage("keep_conversation") private var keepConversation = false

    @ObservedObject private var dictionary = VoiceDictionaryStore.shared
    @ObservedObject private var history = VoiceHistoryStore.shared
    @ObservedObject private var results = ResultStore.shared

    @State private var stats = OverviewStats.empty()
    @State private var newTerm = ""
    @State private var showingClearHistory = false
    @State private var dictionaryTermToDelete: String?
    @State private var historyEntryToDelete: VoiceHistoryEntry?
    @State private var confirmingDisableKeepConversation = false
    @State private var showingAllHistory = false
    @State private var showingAllDictionary = false

    private let collapsedHistoryCount = 5
    private let collapsedDictionaryCount = 5

    private var visibleHistoryEntries: [VoiceHistoryEntry] {
        showingAllHistory ? history.entries : Array(history.entries.prefix(collapsedHistoryCount))
    }

    private var visibleDictionaryTerms: [String] {
        showingAllDictionary ? dictionary.terms : Array(dictionary.terms.prefix(collapsedDictionaryCount))
    }

    var body: some View {
        SettingsPage("个人", subtitle: "你的语音、词典与本机数据") {
            historySection
            dictionarySection
            storageSection
            usageSection
        }
        .onAppear { refreshStats() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStats()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refreshStats()
        }
        .onReceive(results.$records) { _ in
            refreshStats()
        }
        .confirmationDialog(
            "清空全部语音历史？",
            isPresented: $showingClearHistory,
            titleVisibility: .visible
        ) {
            Button("清空", role: .destructive) { history.clear() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删除本机记录，不可恢复；不保存录音。")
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
        .alert("关闭并删除已保存的对话？", isPresented: $confirmingDisableKeepConversation) {
            Button("关闭并删除", role: .destructive) {
                keepConversation = false
                ConversationStore.shared.delete()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("关闭后不再保存或恢复对话；本机已经保存的这一段会一起删除。")
        }
    }

    // MARK: - 最近语音

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader(
                "最近语音",
                hint: history.entries.isEmpty ? "仅存本机" : "\(history.entries.count) 条 · 仅存本机",
                actionTitle: "清空历史",
                actionIsDestructive: true,
                actionDisabled: history.entries.isEmpty
            ) {
                showingClearHistory = true
            }

            SettingsCard {
                if history.entries.isEmpty {
                    SettingsRawRow {
                        Text(historyRetentionDays == 0
                             ? "现在设为不保存语音记录，可在下面的「保存与清理」里修改。"
                             : "还没有语音输入记录")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkMuted)
                    }
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(visibleHistoryEntries.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 { SettingsRowDivider() }
                            VoiceHistoryRow(entry: entry) {
                                historyEntryToDelete = entry
                            }
                        }

                        if history.entries.count > collapsedHistoryCount {
                            SettingsRowDivider()
                            SettingsRawRow(verticalPadding: 8) {
                                Button {
                                    showingAllHistory.toggle()
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(showingAllHistory
                                             ? "收起"
                                             : "显示全部 \(history.entries.count) 条")
                                        Image(systemName: showingAllHistory ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 9, weight: .semibold))
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(KOKLinkButtonStyle())
                            }
                        }
                    }
                }
            }
            SettingsNote("只保存最终文字、来源 App 和时间，不保存录音；超过保留时间会自动清理。")
        }
    }

    // MARK: - 个人词典

    private var dictionarySection: some View {
        VStack(alignment: .leading, spacing: 0) {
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

                        if dictionary.terms.count > collapsedDictionaryCount {
                            SettingsRowDivider()
                            SettingsRawRow(verticalPadding: 8) {
                                Button {
                                    showingAllDictionary.toggle()
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(showingAllDictionary
                                             ? "收起"
                                             : "显示全部 \(dictionary.terms.count) 个词")
                                        Image(systemName: showingAllDictionary ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 9, weight: .semibold))
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(KOKLinkButtonStyle())
                            }
                        }
                    }
                }
            }
            SettingsNote("最多 \(VoiceDictionaryStore.maxTerms) 个词；识别和 AI 整理时都会用到。")
        }
    }

    // MARK: - 保存与清理

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("保存与清理", hint: "只保存在本机")
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsRow("保留语音历史") {
                        Picker("", selection: $historyRetentionDays) {
                            ForEach(VoiceHistoryRetention.allCases) { retention in
                                Text(retention.title).tag(retention.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                        .accessibilityLabel("保留语音历史")
                        .onChange(of: historyRetentionDays) { _, _ in
                            history.pruneIfNeeded()
                        }
                    }
                    SettingsRowDivider()
                    SettingsToggleRow(
                        "退出后保留当前对话",
                        subtitle: "打开后存到本机，下次启动恢复",
                        isOn: keepConversationBinding
                    )
                }
            }
            SettingsNote("语音只存最终文字、来源 App 和时间，不保存录音；截图和参考图不会保存。点「新对话」会清空当前对话，并在 6 秒内可以撤销。")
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

    // MARK: - 使用记录

    private var usageSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("使用记录", hint: "最近 30 天")

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12),
                ],
                spacing: 12
            ) {
                OverviewMetricCard(
                    value: OverviewFormat.count(stats.voiceCount30d),
                    unit: "次",
                    title: "语音输入",
                    help: "近 30 天语音输入的次数"
                )
                OverviewMetricCard(
                    value: OverviewFormat.count(stats.spokenChars30d),
                    unit: "字",
                    title: "口述字数",
                    help: "近 30 天语音识别出的原始字数（AI 整理前）"
                )
                OverviewMetricCard(
                    value: OverviewFormat.count(stats.translationCount30d),
                    unit: "条",
                    title: "翻译记录",
                    help: "近 30 天完成的翻译条数"
                )
                OverviewMetricCard(
                    value: OverviewFormat.count(stats.usedAICount30d),
                    unit: "次",
                    title: "AI 整理",
                    help: "近 30 天用 AI 整理过的语音输入次数"
                )
            }

            OverviewActivityCard(stats: stats)
                .padding(.top, 12)

            SettingsNote("只统计次数、字数与时间；统计在本机，不记录转写文字。")
        }
    }

    private var trimmedNewTerm: String {
        newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func addTerm() {
        guard dictionary.add(newTerm) else { return }
        newTerm = ""
    }

    private func refreshStats() {
        let events = VoiceMetricsStore.shared.loadEvents()
        let translations = results.records
            .filter { $0.kind == .translate }
            .map(\.timestamp)
        stats = OverviewStats.compute(
            now: Date(),
            voiceEvents: events,
            translationTimestamps: translations
        )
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

// MARK: - 指标卡片

private struct OverviewMetricCard: View {
    let value: String
    let unit: String
    let title: String
    let help: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(KOKType.metric)
                    .foregroundStyle(KOKColor.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(KOKColor.inkSecondary)
                }
                Spacer(minLength: 0)
            }

            Text(title)
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.inkSecondary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 108, alignment: .leading)
        .settingsCard()
        .help(help)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 活跃热力图

private struct OverviewActivityCard: View {
    let stats: OverviewStats

    private let cellSize: CGFloat = 14
    private let cellSpacing: CGFloat = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("语音活跃")
                    .font(KOKType.control)
                    .foregroundStyle(KOKColor.ink)
                Spacer()
                Text("最近 \(stats.weeks) 周")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkMuted)
            }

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

            if stats.maxDayCount == 0 {
                Text("开始说话后，这里会按天亮起来。")
                    .font(.system(size: 10))
                    .foregroundStyle(KOKColor.inkMuted)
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
            "语音活跃热力图，最近 \(stats.weeks) 周，共 \(stats.activeDays) 天有记录，当前连续 \(stats.currentStreak) 天，最长连续 \(stats.longestStreak) 天"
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

// MARK: - 格式

private enum OverviewFormat {
    static func count(_ value: Int) -> String {
        if value >= 10000 {
            let tenThousands = Double(value) / 10000
            let text = tenThousands >= 10
                ? String(format: "%.0f", tenThousands)
                : String(format: "%.1f", tenThousands)
            return text.replacingOccurrences(of: ".0", with: "") + "万"
        }
        return "\(value)"
    }
}
