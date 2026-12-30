import XCTest
import AppKit
import HotKey

@MainActor
final class ActionSpeechTests: XCTestCase {
    private func waitFor(_ phase: ActionSpeech.Phase, in session: ActionSpeech) async throws {
        for _ in 0..<100 where session.phase != phase { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(session.phase, phase)
    }

    func testDictatedInstructionReturnedOnceWithoutAutomaticRequest() async throws {
        let voice = VoiceFlowTests.FakeVoice()
        voice.scriptedTranscript = "  改成短信  "
        let session = ActionSpeech(recognizer: voice, authorize: { true })
        var drafts: [String] = []
        session.start(.instruction) { target, text, warning in
            XCTAssertEqual(target, .instruction)
            XCTAssertNil(warning)
            drafts.append(text)
        }
        session.start(.source) { _, _, _ in XCTFail("重复录音不能挤掉正在处理的任务") }
        try await waitFor(.listening, in: session)
        session.finish(); session.finish()
        try await waitFor(.idle, in: session)
        XCTAssertEqual(drafts, ["改成短信"])
        XCTAssertEqual(voice.finishCount, 1)
    }

    func testCancelDuringApprovalDoesNotStartRecording() async throws {
        let voice = VoiceFlowTests.FakeVoice()
        let session = ActionSpeech(recognizer: voice) { try? await Task.sleep(for: .milliseconds(40)); return true }
        session.start(.source) { _, _, _ in XCTFail("已取消") }
        await Task.yield()
        session.cancel()
        try await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(voice.startCount, 0)
        XCTAssertFalse(session.active)
    }

    func testNoPermissionNoAudio() async throws {
        let voice = VoiceFlowTests.FakeVoice()
        let session = ActionSpeech(recognizer: voice, authorize: { false })
        var warning: String?
        session.start(.source) { _, text, reason in warning = reason; XCTAssertTrue(text.isEmpty) }
        try await waitFor(.idle, in: session)
        XCTAssertNotNil(warning)
        XCTAssertEqual(voice.startCount, 0)
    }

    func testLostFocusAfterAuthorizationDoesNotStartMicrophone() async throws {
        let voice = VoiceFlowTests.FakeVoice()
        let session = ActionSpeech(recognizer: voice, authorize: { true })
        session.canListen = { false }
        var warning: String?
        session.start(.instruction) { _, text, issue in warning = issue; XCTAssertTrue(text.isEmpty) }
        try await waitFor(.idle, in: session)
        XCTAssertEqual(voice.startCount, 0)
        XCTAssertNotNil(warning)
    }

    func testDurationLimitStopsAndKeepsPartialDraft() async throws {
        let voice = VoiceFlowTests.FakeVoice()
        voice.scriptedTranscript = "周五"
        voice.errorMessage = "识别中断"
        let session = ActionSpeech(recognizer: voice, timeout: .milliseconds(40), authorize: { true })
        var received = false
        session.start(.source) { _, text, warning in
            received = true
            XCTAssertNotNil(warning)
            XCTAssertEqual(text, "周五")
        }
        try await waitFor(.idle, in: session)
        XCTAssertTrue(received)
        XCTAssertFalse(voice.isRecording)
    }

    func testPausedHotKeyLosesSystemSlot() async throws {
        let domain = "KoK.action.resume.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = ActionStore(defaults: defaults)
        let key = ActionShortcut(key: .j, modifiers: [.option, .control])
        try store.setPaletteShortcut(key)
        let fake = ActionHotKeyTests.FakeSystem()
        let registry = ActionHotKeys(store: store, system: fake, existing: { [] })
        registry.start { _ in XCTFail("不可使用冲突键") }
        let old = try XCTUnwrap(fake.made.first)
        registry.setPaused(true)
        fake.unavailable.insert(.init(shortcut: key))
        registry.setPaused(false)
        XCTAssertNotNil(registry.paletteIssue)
        XCTAssertTrue(old.isPaused)
        XCTAssertNil(old.keyDownHandler)
    }
}
