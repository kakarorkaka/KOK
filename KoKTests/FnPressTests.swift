import AppKit
import Carbon
import HotKey
import XCTest

@MainActor
final class FnPressTests: XCTestCase {
    func testNewFnDefaultAndExplicitModesDoNotMigrateOtherBindings() {
        typealias Mode = VoiceTypingController.FnMode
        XCTAssertEqual(Mode.resolve("", for: .functionKey), .smart)
        XCTAssertEqual(Mode.resolve("hold", for: .functionKey), .hold)
        XCTAssertEqual(Mode.resolve("toggle", for: .functionKey), .toggle)
        XCTAssertEqual(Mode.resolve("smart", for: .none), .toggle)
        XCTAssertEqual(Mode.resolve("", for: .hotKey(.space, .option)), .toggle)
        XCTAssertEqual(Mode.resolve("hold", for: .hotKey(.space, .option)), .hold)
        XCTAssertEqual(FnPress.threshold, .milliseconds(300))
    }

    func testPhysicalKeyOnlyAndChordSuppression() {
        let fn = Int64(kVK_Function)
        XCTAssertEqual(FunctionKeyMonitor.edge(type: .flagsChanged, flags: .maskSecondaryFn, keyCode: fn), .down)
        XCTAssertEqual(FunctionKeyMonitor.edge(type: .flagsChanged, flags: [], keyCode: fn), .up)
        XCTAssertEqual(FunctionKeyMonitor.edge(type: .flagsChanged, flags: [.maskAlphaShift, .maskSecondaryFn], keyCode: fn), .down)
        XCTAssertEqual(FunctionKeyMonitor.edge(type: .keyDown, flags: [], keyCode: fn), .down)
        XCTAssertEqual(FunctionKeyMonitor.edge(type: .keyUp, flags: .maskSecondaryFn, keyCode: fn), .up)
        for code in [kVK_LeftArrow, kVK_F12, kVK_Delete, kVK_Escape, kVK_ANSI_C] {
            XCTAssertEqual(FunctionKeyMonitor.edge(type: .keyDown, flags: .maskSecondaryFn, keyCode: Int64(code)), .chord)
            XCTAssertEqual(FunctionKeyMonitor.edge(type: .keyUp, flags: [], keyCode: Int64(code)), .ignore)
        }
        XCTAssertEqual(FunctionKeyMonitor.edge(type: .flagsChanged, flags: [.maskShift, .maskSecondaryFn], keyCode: fn), .chord)
        XCTAssertEqual(FunctionKeyMonitor.edge(type: .flagsChanged, flags: .maskSecondaryFn, keyCode: Int64(kVK_LeftArrow)), .ignore)
    }

    func testTapStartsOnlyDictationAndLongSecondPressOnlyStopsIt() async throws {
        let key = FnPress()
        var taps = 0
        let hold = { XCTFail("听写不能读取材料"); return false }
        let finish: (Bool) -> Void = { _ in XCTFail("不能提交 AI 指令") }
        key.begin(after: .milliseconds(12), tap: { taps += 1 }, hold: hold, finish: finish)
        key.end()
        key.begin(after: .milliseconds(12), tap: { taps += 1 }, hold: nil, finish: finish)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(taps, 1)
        key.end()
        key.end()
        XCTAssertEqual(taps, 2)
        XCTAssertFalse(key.active)
    }

    func testChordStopsBothPendingAndHeldGesturesAndCannotRestartOnUp() async throws {
        let key = FnPress()
        var calls: [String] = []
        func start() {
            key.begin(after: .milliseconds(8), tap: { calls.append("tap") },
                      hold: { calls.append("hold"); return true },
                      finish: { calls.append($0 ? "cancel" : "finish") })
        }
        start()
        key.end(cancelled: true)
        key.end()
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertTrue(calls.isEmpty)
        start()
        start()
        try await Task.sleep(for: .milliseconds(35))
        key.end(cancelled: true)
        key.end()
        XCTAssertEqual(calls, ["hold", "cancel"])
        start()
        try await Task.sleep(for: .milliseconds(35))
        key.end()
        key.end()
        XCTAssertEqual(calls, ["hold", "cancel", "hold", "finish"])
    }

    func testExpiredThresholdCannotBecomeTapWhenTimerHasNotRun() async {
        let key = FnPress()
        key.begin(after: .zero, tap: { XCTFail("已超过时限") }, hold: { false }, finish: { _ in })
        key.end()
        await Task.yield()
        XCTAssertFalse(key.active)
    }

    func testDeniedHoldNeverTurnsIntoTap() async throws {
        let key = FnPress()
        key.begin(after: .milliseconds(5), tap: { XCTFail("来源已变") },
                  hold: { false }, finish: { _ in XCTFail("未开始") })
        try await Task.sleep(for: .milliseconds(30))
        key.end()
        XCTAssertFalse(key.active)
    }
}
