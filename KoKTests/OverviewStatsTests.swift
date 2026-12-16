//
//  OverviewStatsTests.swift
//  KoKTests
//
//  概览页的本地统计：近 30 天聚合、热力图对齐与连续天数。
//

import XCTest

final class OverviewStatsTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.firstWeekday = 2
        return calendar
    }()

    private var now: Date {
        makeDate(2026, 12, 16, hour: 12)
    }

    func testRecent30DayMetricsExcludeOlderEventsAndTranslations() {
        let events = [
            makeEvent(at: makeDate(2026, 12, 16), rawChars: 20, usedAI: true, aiApplied: true, totalLatency: 1.0),
            makeEvent(at: makeDate(2026, 12, 15), rawChars: 10, usedAI: true, aiApplied: false, totalLatency: 2.0),
            makeEvent(at: makeDate(2026, 11, 1), rawChars: 100, usedAI: true, aiApplied: true, totalLatency: 5.0),
        ]
        let translations = [
            makeDate(2026, 12, 16),
            makeDate(2026, 11, 1),
        ]

        let stats = OverviewStats.compute(
            now: now,
            voiceEvents: events,
            translationTimestamps: translations,
            calendar: calendar
        )

        XCTAssertEqual(stats.voiceCount30d, 2)
        XCTAssertEqual(stats.spokenChars30d, 30)
        XCTAssertEqual(stats.translationCount30d, 1)
        XCTAssertEqual(stats.usedAICount30d, 2)
        XCTAssertEqual(stats.aiAppliedCount30d, 1)
        XCTAssertEqual(stats.aiAppliedRate ?? 0, 0.5, accuracy: 0.0001)
        XCTAssertEqual(stats.totalLatencyP50 ?? 0, 1.5, accuracy: 0.0001)
    }

    func testAIResultRateIsNilWithoutAIUsage() {
        let stats = OverviewStats.compute(
            now: now,
            voiceEvents: [],
            translationTimestamps: [],
            calendar: calendar
        )

        XCTAssertNil(stats.aiAppliedRate)
        XCTAssertNil(stats.totalLatencyP50)
    }

    func testHeatmapGridStartsOnFirstWeekdayAndEndsOnTodayWeek() {
        let today = calendar.startOfDay(for: now)
        let events = [
            makeEvent(at: today, rawChars: 12),
            makeEvent(at: calendar.date(byAdding: .day, value: -1, to: today)!, rawChars: 8),
        ]

        let stats = OverviewStats.compute(
            now: now,
            voiceEvents: events,
            translationTimestamps: [],
            calendar: calendar,
            weeks: 4
        )

        XCTAssertEqual(stats.days.count, 28)
        XCTAssertEqual(stats.weeks, 4)
        XCTAssertEqual(stats.weekdayLabels, ["一", "二", "三", "四", "五", "六", "日"])
        XCTAssertEqual(
            stats.days.first.map { calendar.component(.weekday, from: $0.date) },
            calendar.firstWeekday
        )
        XCTAssertEqual(
            stats.days.last.map { calendar.component(.weekday, from: $0.date) },
            ((calendar.firstWeekday - 1 + 6) % 7) + 1
        )

        let todayDay = stats.days.first { calendar.isDate($0.date, inSameDayAs: today) }
        XCTAssertEqual(todayDay?.count, 1)
        XCTAssertEqual(todayDay?.isFuture, false)

        let weekday = calendar.component(.weekday, from: today)
        let offsetFromWeekStart = (weekday - calendar.firstWeekday + 7) % 7
        let expectedFutureDays = 6 - offsetFromWeekStart
        XCTAssertEqual(stats.days.filter(\.isFuture).count, expectedFutureDays)
        XCTAssertEqual(stats.activeDays, 2)
    }

    func testStreaksIncludeYesterdayAndKeepLongestAcrossGridRange() {
        let currentDays = [0, 1, 2].map {
            calendar.date(byAdding: .day, value: -$0, to: calendar.startOfDay(for: now))!
        }
        let olderRun = (-24...(-20)).map {
            calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: now))!
        }
        let events = (currentDays + olderRun).map { makeEvent(at: $0, rawChars: 5) }

        let stats = OverviewStats.compute(
            now: now,
            voiceEvents: events,
            translationTimestamps: [],
            calendar: calendar,
            weeks: 2
        )

        XCTAssertEqual(stats.currentStreak, 3)
        XCTAssertEqual(stats.longestStreak, 5)
        XCTAssertEqual(stats.activeDays, 3)
    }

    func testCurrentStreakFallsBackToYesterdayBeforeFirstEventToday() {
        let days = [1, 2].map {
            calendar.date(byAdding: .day, value: -$0, to: calendar.startOfDay(for: now))!
        }
        let events = days.map { makeEvent(at: $0, rawChars: 5) }

        let stats = OverviewStats.compute(
            now: now,
            voiceEvents: events,
            translationTimestamps: [],
            calendar: calendar
        )

        XCTAssertEqual(stats.currentStreak, 2)
    }

    // MARK: - Helpers

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        return calendar.date(from: components)!
    }

    private func makeEvent(
        at date: Date,
        rawChars: Int,
        usedAI: Bool = false,
        aiApplied: Bool = false,
        totalLatency: TimeInterval? = nil
    ) -> VoiceDictationMetric {
        VoiceDictationMetric(
            id: UUID(),
            createdAt: date,
            targetApp: "测试 App",
            modelName: usedAI ? "deepseek-flash" : nil,
            inputTokens: nil,
            outputTokens: nil,
            cachedInputTokens: nil,
            reasoningTokens: nil,
            rawChars: rawChars,
            finalChars: rawChars,
            speechDuration: 1,
            sttLatency: nil,
            llmLatency: nil,
            insertLatency: nil,
            totalLatency: totalLatency,
            outcome: .inserted,
            usedAI: usedAI,
            aiApplied: aiApplied,
            disabledThinking: nil
        )
    }
}
