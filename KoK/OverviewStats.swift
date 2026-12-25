//
//  OverviewStats.swift
//  KoK
//
//  设置 ▸ 个人 ▸ 使用记录 的本机统计：近 30 天用量与最近 28 周的语音活跃。
//  只读 voice-metrics.jsonl 里已有的时间、字数、耗时，不记录转写内容。
//

import Foundation

struct OverviewStats {
    struct Day: Identifiable, Equatable {
        let date: Date
        let count: Int
        let isFuture: Bool

        var id: Date { date }
    }

    let voiceCount30d: Int
    let spokenChars30d: Int
    let translationCount30d: Int
    let usedAICount30d: Int
    let aiAppliedCount30d: Int
    let aiAppliedRate: Double?
    let totalLatencyP50: TimeInterval?

    let activeDays: Int
    let currentStreak: Int
    let longestStreak: Int

    let days: [Day]
    let weeks: Int
    let weekdayLabels: [String]
    let startMonthLabel: String
    let endMonthLabel: String
    let maxDayCount: Int

    static func empty(
        now: Date = Date(),
        calendar: Calendar = .current,
        weeks: Int = 28
    ) -> OverviewStats {
        compute(
            now: now,
            voiceEvents: [],
            translationTimestamps: [],
            calendar: calendar,
            weeks: weeks
        )
    }

    static func compute(
        now: Date = Date(),
        voiceEvents: [VoiceDictationMetric],
        translationTimestamps: [Date],
        calendar: Calendar = .current,
        weeks: Int = 28
    ) -> OverviewStats {
        let resolvedWeeks = max(weeks, 1)
        let today = calendar.startOfDay(for: now)
        let statsStart = calendar.date(byAdding: .day, value: -29, to: today) ?? today

        let recentEvents = voiceEvents.filter {
            $0.createdAt >= statsStart && $0.createdAt <= now
        }
        let recentTranslations = translationTimestamps.filter {
            $0 >= statsStart && $0 <= now
        }

        let usedAI = recentEvents.filter(\.usedAI).count
        let aiApplied = recentEvents.filter(\.aiApplied).count
        let aiRate = usedAI > 0
            ? min(1, max(0, Double(aiApplied) / Double(usedAI)))
            : nil
        let latencies = recentEvents.compactMap(\.totalLatency)
        let latencyP50 = percentile(latencies, 50)

        // 按天聚合：热力图、活跃天数与连续天数都从这里来。
        let grouped = Dictionary(
            grouping: voiceEvents.filter { $0.createdAt <= now },
            by: { calendar.startOfDay(for: $0.createdAt) }
        )
        let countsByDay = grouped.mapValues(\.count)
        let eventDays = Set(countsByDay.keys)

        let todayWeekday = calendar.component(.weekday, from: today)
        let offsetFromWeekStart = (todayWeekday - calendar.firstWeekday + 7) % 7
        let weekEnd = calendar.date(byAdding: .day, value: 6 - offsetFromWeekStart, to: today) ?? today
        let totalDays = resolvedWeeks * 7
        let gridStart = calendar.date(byAdding: .day, value: -(totalDays - 1), to: weekEnd) ?? today

        var days: [Day] = []
        days.reserveCapacity(totalDays)
        for index in 0..<totalDays {
            let date = calendar.date(byAdding: .day, value: index, to: gridStart) ?? gridStart
            let isFuture = date > today
            days.append(
                Day(
                    date: date,
                    count: isFuture ? 0 : countsByDay[date, default: 0],
                    isFuture: isFuture
                )
            )
        }

        // 界面是中文，月份标签也用「月」，星期标签固定用中文初字，避免中英混排。
        let symbols = ["日", "一", "二", "三", "四", "五", "六"]
        let startIndex = max(0, min(symbols.count - 1, calendar.firstWeekday - 1))
        let weekdayLabels = Array(symbols[startIndex...]) + Array(symbols[..<startIndex])

        let startMonth = calendar.component(.month, from: days.first?.date ?? today)
        let endMonth = calendar.component(.month, from: today)

        return OverviewStats(
            voiceCount30d: recentEvents.count,
            spokenChars30d: recentEvents.reduce(0) {
                $0 + ($1.rawChars ?? $1.finalChars ?? 0)
            },
            translationCount30d: recentTranslations.count,
            usedAICount30d: usedAI,
            aiAppliedCount30d: aiApplied,
            aiAppliedRate: aiRate,
            totalLatencyP50: latencyP50,
            activeDays: days.filter { !$0.isFuture && $0.count > 0 }.count,
            currentStreak: currentStreak(eventDays: eventDays, today: today, calendar: calendar),
            longestStreak: longestStreak(eventDays: eventDays, calendar: calendar),
            days: days,
            weeks: resolvedWeeks,
            weekdayLabels: weekdayLabels,
            startMonthLabel: "\(startMonth)月",
            endMonthLabel: "\(endMonth)月",
            maxDayCount: days.map(\.count).max() ?? 0
        )
    }

    private static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rank = min(1, max(0, p / 100)) * Double(sorted.count - 1)
        let lower = Int(rank.rounded(.down))
        let upper = Int(rank.rounded(.up))
        guard lower != upper else { return sorted[lower] }
        let fraction = rank - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * fraction
    }

    private static func currentStreak(
        eventDays: Set<Date>,
        today: Date,
        calendar: Calendar
    ) -> Int {
        var cursor = today
        if !eventDays.contains(cursor) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: cursor) else {
                return 0
            }
            cursor = yesterday
        }

        var streak = 0
        while eventDays.contains(cursor) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else {
                break
            }
            cursor = previous
        }
        return streak
    }

    private static func longestStreak(
        eventDays: Set<Date>,
        calendar: Calendar
    ) -> Int {
        let sorted = eventDays.sorted()
        var longest = 0
        var run = 0
        var previous: Date?

        for day in sorted {
            if let previous,
               let expected = calendar.date(byAdding: .day, value: 1, to: previous),
               calendar.isDate(day, inSameDayAs: expected) {
                run += 1
            } else {
                run = 1
            }
            longest = max(longest, run)
            previous = day
        }
        return longest
    }
}
