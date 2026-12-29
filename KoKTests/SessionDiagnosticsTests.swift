import XCTest

@MainActor
final class SessionDiagnosticsTests: XCTestCase {
    private static let session = SessionDiagnostics()

    func testWindowPercentilesExcludeCancelledAndInvalidTimes() {
        let session = Self.session
        session.clear()
        defer { session.clear() }
        for i in 1...130 { session.record(.translation, .completed, seconds: Double(i) / 1000) }
        session.record(.translation, .cancelled, seconds: 1)
        session.record(.translation, .completed, seconds: .nan)
        session.record(.translation, .interrupted, seconds: 88)
        var report = DiagnosticsReport()
        session.append(to: &report)
        XCTAssertEqual(report.sections.count, 2)
        XCTAssertTrue(report.render().contains("最近 100 次"))
        XCTAssertTrue(report.render().contains("最近一次中断，有效耗时 97 次"))
        XCTAssertTrue(report.render().contains("P50 82 ms，P95 126 ms"))
    }

    func testVoiceFallbackIsNotSuccessfulInsertionAndClearEmptiesReport() {
        let session = Self.session
        session.clear()
        session.recordVoice(.inserted, seconds: 0.501)
        session.recordVoice(.fallbackNoTarget, seconds: 6)
        var report = DiagnosticsReport()
        session.append(to: &report)
        XCTAssertTrue(report.render().contains("位置无法确认"))
        XCTAssertTrue(report.render().contains("P95 501 ms"))
        XCTAssertTrue(report.render().contains("不足 30 次"))
        session.clear()
        var empty = DiagnosticsReport()
        session.append(to: &empty)
        XCTAssertTrue(empty.sections.isEmpty)
    }
}
