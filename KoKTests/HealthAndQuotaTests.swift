//
//  HealthAndQuotaTests.swift
//  KoKTests
//
//  额度分档与诊断报告脱敏。
//

import XCTest

final class BuiltinQuotaLevelTests: XCTestCase {

    private func amount(limit: Int, used: Int, remaining: Int?) -> BuiltinServiceUsage.Amount {
        BuiltinServiceUsage.Amount(limit: limit, used: used, remaining: remaining)
    }

    func testPlentyRemainingIsHealthy() {
        XCTAssertEqual(BuiltinQuotaLevel.classify(amount(limit: 100, used: 10, remaining: 90)), .healthy)
    }

    func testUnderTwentyPercentIsLow() {
        XCTAssertEqual(BuiltinQuotaLevel.classify(amount(limit: 100, used: 85, remaining: 15)), .low)
    }

    func testZeroRemainingIsExhausted() {
        XCTAssertEqual(BuiltinQuotaLevel.classify(amount(limit: 100, used: 100, remaining: 0)), .exhausted)
    }

    func testMissingRemainingFallsBackToLimitMinusUsed() {
        XCTAssertEqual(BuiltinQuotaLevel.classify(amount(limit: 10, used: 9, remaining: nil)), .low)
        XCTAssertEqual(BuiltinQuotaLevel.classify(amount(limit: 10, used: 10, remaining: nil)), .exhausted)
    }

    func testZeroLimitDoesNotDivideByZero() {
        XCTAssertEqual(BuiltinQuotaLevel.classify(amount(limit: 0, used: 0, remaining: 0)), .exhausted)
    }
}

@MainActor
final class DiagnosticsReportTests: XCTestCase {

    func testReportNeverContainsCredentialsOrUserContent() {
        // 在共享单例里放一段「机密」，确认它不会出现在报告里。
        let store = VoiceDictionaryStore.shared
        let previousTerms = store.terms
        let previousToggle = store.appliesToText
        defer {
            store.replaceAll(previousTerms)
            store.appliesToText = previousToggle
        }
        store.replaceAll(["机密词条ABC"])

        let report = DiagnosticsCollector.collect(secureStoreAvailable: true).render()

        XCTAssertFalse(report.contains("机密词条ABC"), "诊断报告不能带出词条内容")
        XCTAssertFalse(report.lowercased().contains("sk-"), "诊断报告不能带出 API Key")
        XCTAssertTrue(report.contains("本报告不含 API Key"))
    }

    func testReportContainsActionableFacts() {
        let report = DiagnosticsCollector.collect(secureStoreAvailable: false).render()

        XCTAssertTrue(report.contains("版本"))
        XCTAssertTrue(report.contains("辅助功能"))
        XCTAssertTrue(report.contains("屏幕录制"))
        XCTAssertTrue(report.contains("凭据安全存储"))
        XCTAssertTrue(report.contains("退回明文"), "钥匙串不可用时必须如实写进报告")
    }

    func testRenderListsEveryLine() {
        var report = DiagnosticsReport()
        report.add("甲", "1")
        report.add("乙", "2")

        let text = report.render()
        XCTAssertTrue(text.contains("- 甲：1"))
        XCTAssertTrue(text.contains("- 乙：2"))
    }
}
