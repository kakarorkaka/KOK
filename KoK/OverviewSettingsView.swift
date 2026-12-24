//
//  OverviewSettingsView.swift
//  KoK
//
//  设置 ▸ 高级 ▸ 用量：本机用量仪表盘。
//  使用与设置其他页相同的固定页头、分组节奏和卡片，不引入营销、升级或推荐模块。
//

import AppKit
import SwiftUI

struct OverviewSettingsTab: View {
    @ObservedObject private var engines = EngineManager.shared
    @ObservedObject private var hotkeys = HotKeyManager.shared
    @ObservedObject private var history = VoiceHistoryStore.shared
    @ObservedObject private var results = ResultStore.shared
    @ObservedObject private var voiceShortcuts = VoiceShortcutManager.shared

    @State private var stats = OverviewStats.empty()

    var body: some View {
        SettingsPage("用量", subtitle: "近 30 天的本机统计，只保存在这台 Mac") {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    insightsColumn
                        .frame(minWidth: 560, maxWidth: .infinity, alignment: .leading)
                    rightRail
                        .frame(width: 224, alignment: .top)
                        // 与左栏第一个分组标题对齐，避免右栏卡片高出一截。
                        .padding(.top, KOKSettings.sectionHeaderTopPadding)
                }

                VStack(alignment: .leading, spacing: 16) {
                    insightsColumn
                    rightRail
                }
            }
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refresh()
        }
        .onReceive(results.$records) { _ in
            refresh()
        }
    }

    // MARK: - 左栏：近 30 天

    private var insightsColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsSectionHeader("近 30 天", hint: "翻译 \(stats.translationCount30d) 条")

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
                    value: OverviewFormat.percent(stats.aiAppliedRate).value,
                    unit: OverviewFormat.percent(stats.aiAppliedRate).unit,
                    title: "AI 整理改动率",
                    help: aiRateHelp
                )
                OverviewMetricCard(
                    value: OverviewFormat.latency(stats.totalLatencyP50).value,
                    unit: OverviewFormat.latency(stats.totalLatencyP50).unit,
                    title: "平均落字延迟",
                    help: "近 30 天从松手到完成落字的中位数"
                )
            }

            OverviewActivityCard(stats: stats)
        }
    }

    private var aiRateHelp: String {
        guard stats.usedAICount30d > 0 else {
            return "近 30 天还没有使用 AI 整理"
        }
        return "近 30 天使用 AI 整理 \(stats.usedAICount30d) 次，其中 \(stats.aiAppliedCount30d) 次文本实际发生改动"
    }

    // MARK: - 右栏

    private var rightRail: some View {
        VStack(alignment: .leading, spacing: 14) {
            shortcutsCard
            statusCard
            recentVoiceCard
        }
    }

    private var shortcutsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("快捷键")
                    .font(KOKType.control)
                    .foregroundStyle(KOKColor.ink)
                Spacer()
                Button("修改") { open(.general) }
                    .buttonStyle(KOKLinkButtonStyle())
            }

            LazyVGrid(
                columns: [
                    GridItem(.adaptive(minimum: 96), spacing: 14, alignment: .leading),
                ],
                alignment: .leading,
                spacing: 14
            ) {
                ForEach(shortcutItems) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.title)
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkSecondary)
                        if let shortcut = item.shortcut {
                            KOKShortcutKeys(shortcut: shortcut)
                        } else {
                            Text("未设置")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkMuted)
                        }
                    }
                }
            }
        }
        .padding(16)
        .settingsCard()
    }

    private struct ShortcutItem: Identifiable {
        let id: String
        let title: String
        let shortcut: String?
    }

    private var shortcutItems: [ShortcutItem] {
        var items: [ShortcutItem] = []

        func append(_ action: HotKeyAction, id: String, title: String) {
            items.append(
                ShortcutItem(
                    id: id,
                    title: title,
                    shortcut: hotkeys.shortcut(for: action)?.displayString
                )
            )
        }

        append(.translate, id: "translate", title: "翻译")
        append(.chat, id: "chat", title: "语音提问")
        if voiceShortcuts.shortcut.isEnabled {
            items.append(ShortcutItem(id: "voice", title: "语音输入", shortcut: voiceShortcuts.shortcut.displayString))
        }
        append(.screenshot, id: "screenshot", title: "截图")
        append(.speak, id: "speak", title: "朗读")
        return items
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .firstTextBaseline) {
                Text("当前配置")
                    .font(KOKType.control)
                    .foregroundStyle(KOKColor.ink)
                Spacer()
                Button("管理") { open(.engine) }
                    .buttonStyle(KOKLinkButtonStyle())
            }

            statusRow("翻译", engines.selectedEngine?.name ?? "未选择")
            statusRow("对话", engines.selectedChatEngine?.name ?? "未选择")
            statusRow("可用引擎", "\(engines.engines.count) 个")
        }
        .padding(16)
        .settingsCard()
    }

    private func statusRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.inkSecondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(KOKColor.ink)
                .lineLimit(1)
                .truncationMode(.tail)
                .multilineTextAlignment(.trailing)
        }
    }

    private var recentVoiceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("最近语音")
                    .font(KOKType.control)
                    .foregroundStyle(KOKColor.ink)
                Spacer()
                Button("查看全部") { openVoiceHistory() }
                    .buttonStyle(KOKLinkButtonStyle())
            }

            if history.entries.isEmpty {
                Text("还没有保存的语音记录")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkMuted)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(history.entries.prefix(2))) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.text)
                                .font(.system(size: 12.5))
                                .foregroundStyle(KOKColor.ink)
                                .lineLimit(2)
                            Text("\(entry.targetApp.isEmpty ? "未知 App" : entry.targetApp) · \(OverviewDateFormat.short(entry.createdAt))")
                                .font(.system(size: 10))
                                .foregroundStyle(KOKColor.inkMuted)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(16)
        .settingsCard()
    }

    // MARK: - 数据

    private func open(_ tab: SettingsTab) {
        SettingsRouter.shared.tab = tab
    }

    private func openVoiceHistory() {
        let router = SettingsRouter.shared
        router.advancedSection = .voice
        router.pendingScrollID = "voice-history"
        router.tab = .advanced
    }

    private func refresh() {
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

    static func percent(_ rate: Double?) -> (value: String, unit: String) {
        guard let rate else { return ("—", "") }
        return (String(format: "%.0f", rate * 100), "%")
    }

    static func latency(_ seconds: TimeInterval?) -> (value: String, unit: String) {
        guard let seconds else { return ("—", "") }
        if seconds < 1 {
            return (String(format: "%.0f", seconds * 1000), "ms")
        }
        return (String(format: "%.2f", seconds), "s")
    }
}

/// 应用界面是中文，日期也保持中文的短格式，避免跟随系统语言出现英文日期。
private enum OverviewDateFormat {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()

    static func short(_ date: Date) -> String {
        formatter.string(from: date)
    }
}
