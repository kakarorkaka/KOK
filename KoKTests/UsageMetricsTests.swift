//
//  UsageMetricsTests.swift
//  KoKTests
//
//  使用数据的三条硬约束（阶段二 T8）：
//  1. 事件里只有枚举和数字——没有任何自由文本，所以带不出用户内容
//  2. 只写本机；关掉之后一条都不写
//  3. 汇总能回答「激活了吗、多久第一次成功、留下来了吗」
//
//  测试用临时文件 + 临时 UserDefaults 域，不碰用户真实的使用数据。
//

import XCTest
import AppKit

@MainActor
final class UsageMetricsTests: XCTestCase {

    private var directory: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-usage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suiteName = "KoKTests-usage-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func makeStore(
        enabled: Bool? = true,
        fileName: String = "usage.jsonl"
    ) -> UsageMetricsStore {
        UsageMetricsStore(
            fileURL: directory.appendingPathComponent(fileName),
            defaults: defaults,
            appVersion: "test",
            enabledOverride: enabled
        )
    }

    // MARK: - 只记枚举与数字

    func testEventHasNoFreeTextFields() throws {
        let store = makeStore()
        let event = try XCTUnwrap(store.record(.translateCompleted, duration: 1.5))

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(event)
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )

        XCTAssertEqual(
            Set(object.keys),
            ["id", "kind", "date", "durationMs", "appCategory", "appVersion"],
            "事件里只能有这六个字段：新增字段必须先在这里过一遍"
        )
    }

    func testStoredFileNeverContainsAppNameOrBundleIdentifier() throws {
        let store = makeStore()
        let app = try XCTUnwrap(
            NSWorkspace.shared.frontmostApplication
                ?? NSWorkspace.shared.runningApplications.first { !$0.isTerminated }
        )
        store.record(.dictationInserted, duration: 0.8, app: app)

        let text = try String(contentsOf: directory.appendingPathComponent("usage.jsonl"), encoding: .utf8)
        if let bundleIdentifier = app.bundleIdentifier {
            XCTAssertFalse(text.contains(bundleIdentifier), "不能留下 bundle id")
        }
        if let name = app.localizedName, !name.isEmpty {
            XCTAssertFalse(text.contains(name), "不能留下 App 名字")
        }
        XCTAssertTrue(text.contains("\"kind\":\"dictationInserted\""))
    }

    func testAppCategoryMapsKnownBundlesWithoutStoringThem() {
        XCTAssertEqual(UsageAppCategory.from(bundleIdentifier: "com.apple.mail"), .mail)
        XCTAssertEqual(UsageAppCategory.from(bundleIdentifier: "com.tencent.xinWeChat"), .chat)
        XCTAssertEqual(UsageAppCategory.from(bundleIdentifier: "com.apple.dt.Xcode"), .code)
        XCTAssertEqual(UsageAppCategory.from(bundleIdentifier: "com.google.Chrome"), .browser)
        XCTAssertEqual(UsageAppCategory.from(bundleIdentifier: "com.apple.Notes"), .notes)
        XCTAssertEqual(UsageAppCategory.from(bundleIdentifier: "com.example.whatever"), .other)
        XCTAssertEqual(UsageAppCategory.from(bundleIdentifier: nil), .unknown)
    }

    // MARK: - 开关

    func testRecordsNothingWhenDisabled() throws {
        let store = makeStore(enabled: false)

        XCTAssertNil(store.record(.translateCompleted))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: directory.appendingPathComponent("usage.jsonl").path),
            "关掉之后不该创建文件"
        )
        XCTAssertTrue(store.loadEvents().isEmpty)
    }

    func testPermissionEventsAreRecordedOnlyOnce() throws {
        let store = makeStore()

        store.notePermissionStates(accessibility: true, microphone: true, screenRecording: false)
        store.notePermissionStates(accessibility: true, microphone: true, screenRecording: false)

        let kinds = store.loadEvents().map(\.kind)
        XCTAssertEqual(kinds.filter { $0 == .permissionAccessibilityGranted }.count, 1)
        XCTAssertEqual(kinds.filter { $0 == .permissionMicrophoneGranted }.count, 1)
        XCTAssertFalse(kinds.contains(.permissionScreenRecordingGranted))
    }

    func testClearRemovesEverything() throws {
        let store = makeStore()
        store.record(.appLaunched)
        store.record(.translateCompleted, duration: 1)
        XCTAssertFalse(store.loadEvents().isEmpty)

        store.clear()

        XCTAssertTrue(store.loadEvents().isEmpty)
    }

    // MARK: - 漏斗汇总

    func testSummaryAnswersActivationAndRetention() {
        let now = Date()
        let day: TimeInterval = 86_400
        let events = [
            event(.appLaunched, at: now.addingTimeInterval(-30 * day)),
            event(.translateCompleted, at: now.addingTimeInterval(-30 * day + 120)),
            event(.translateReplaced, at: now.addingTimeInterval(-30 * day + 300)),
            event(.dictationInserted, at: now.addingTimeInterval(-29 * day)),
            event(.askCompleted, at: now.addingTimeInterval(-22 * day)),
            event(.translateFailed, at: now.addingTimeInterval(-1 * day))
        ]

        let summary = UsageMetricsStore.summarize(events, windowDays: 30, now: now)

        XCTAssertEqual(summary.firstLaunch, events[0].date)
        XCTAssertEqual(summary.firstSuccess, events[2].date)
        XCTAssertEqual(try XCTUnwrap(summary.timeToFirstSuccess), 300, accuracy: 1)
        XCTAssertEqual(summary.appliedResults, 2, "写回与插入各算一次成功")
        XCTAssertEqual(summary.activeDays, 4)
        XCTAssertEqual(summary.inputModes.count, 3, "翻译、听写、提问各算一种")
        XCTAssertTrue(summary.usedMultipleInputModes)
        XCTAssertEqual(summary.activeWeeks, [0, 1, 4], "第 0/1/4 周有活动")
    }

    func testSuccessRateIsNilWithoutSamples() {
        let summary = UsageMetricsStore.summarize([], windowDays: 30)
        XCTAssertNil(summary.successRate(success: .translateCompleted, failure: .translateFailed))
        XCTAssertNil(summary.timeToFirstSuccess)
    }

    func testSummaryOnlyCountsRecentEventsInWindow() {
        let now = Date()
        let day: TimeInterval = 86_400
        let events = [
            event(.translateReplaced, at: now.addingTimeInterval(-60 * day)),
            event(.translateReplaced, at: now.addingTimeInterval(-2 * day))
        ]

        let summary = UsageMetricsStore.summarize(events, windowDays: 30, now: now)

        XCTAssertEqual(summary.appliedResults, 1, "窗口外的不算")
        XCTAssertEqual(summary.firstSuccess, events[0].date, "首次成功不受窗口限制")
    }

    // MARK: - 保留期

    func testPruneDropsEventsOlderThanRetention() throws {
        let url = directory.appendingPathComponent("usage.jsonl")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let old = event(.translateCompleted, at: Date().addingTimeInterval(-200 * 86_400))
        let fresh = event(.translateCompleted, at: Date().addingTimeInterval(-1 * 86_400))
        var data = try encoder.encode(old)
        data.append(0x0A)
        data.append(try encoder.encode(fresh))
        data.append(0x0A)
        try data.write(to: url)

        let store = makeStore()
        store.prune()

        let kept = store.loadEvents()
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(kept.first?.id, fresh.id)
    }

    // MARK: - 辅助

    private func event(
        _ kind: UsageEventKind,
        at date: Date,
        durationMs: Int? = nil,
        app: UsageAppCategory = .other
    ) -> UsageEvent {
        UsageEvent(
            id: UUID(),
            kind: kind,
            date: date,
            durationMs: durationMs,
            appCategory: app,
            appVersion: "test"
        )
    }
}
