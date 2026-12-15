//
//  VoiceFlowTests.swift
//  KoKTests
//
//  第 3 轮第二段：按住说话提问链路的手感（#12 #13 #14 #15 #31 #32）。
//
//  - #12 松手后不再直接发送：转写结果放进输入框，用户可修改 / 取消，确认后按 ↩ 发送
//  - #13 带上的上下文（选中文字 / 图片）在发出前可见，可单独移除
//  - #14 只采用 KoK 自己刚写进剪贴板的图片；很久以前复制的图片不会被带上
//  - #15 选中文字与图片同时存在时两者都带上
//  - #31 录音有倒计时；到 60 秒上限不自动发送，停在输入框等确认
//  - #32 语音进行期间用全局 Esc 监听取消（只认 Esc，命中一次后自动卸掉）
//
//  测试不联网（注入流来源），不碰麦克风（注入 FakeVoice），
//  不触发系统权限弹窗（permission 闭包注入），不碰用户数据（临时目录 + 命名剪贴板）。
//

import XCTest
import AppKit
import Combine

@MainActor
final class VoiceFlowTests: XCTestCase {

    /// 假的语音识别：不碰麦克风，按脚本返回转写文本
    final class FakeVoice: ObservableObject, VoiceRecognizing {
        var isRecording = false
        var transcript = ""
        var errorMessage: String?
        var audioLevel: CGFloat = 0
        var recordingDuration: TimeInterval = 5

        var scriptedTranscript = ""
        private(set) var startCount = 0
        private(set) var finishCount = 0
        private(set) var cancelCount = 0

        func start(localeIdentifier: String, contextualStrings: [String]) throws {
            startCount += 1
            isRecording = true
        }

        @discardableResult
        func finish() async -> String {
            finishCount += 1
            isRecording = false
            transcript = scriptedTranscript
            return scriptedTranscript
        }

        func cancel() {
            cancelCount += 1
            isRecording = false
            transcript = ""
        }
    }

    nonisolated final class Counter {
        private(set) var value = 0
        func increment() { value += 1 }
    }

    private var tempDirectory: URL!
    private var store: ResultStore!
    private var fakeVoice: FakeVoice!
    private var viewModel: ChatViewModel!

    override func setUp() async throws {
        try await super.setUp()
        UserDefaults.standard.removeObject(forKey: "translation_direction")
        ClipboardImageProvenance.reset()

        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-voice-\(UUID().uuidString)", isDirectory: true)
        store = ResultStore(directory: tempDirectory)
        fakeVoice = FakeVoice()
        viewModel = ChatViewModel(
            resultStore: store,
            conversationStore: ConversationStore(directory: tempDirectory.appendingPathComponent("conversation", isDirectory: true)),
            voice: fakeVoice
        )
        // 测试里不触发系统权限弹窗
        viewModel.voicePermissionCheck = { false }
        viewModel.voicePermissionRequest = { (microphone: true, speech: true) }

        let model = ProviderModel(id: UUID(), name: "测试模型", modelName: "test-model", isEnabled: true)
        EngineManager.shared.providers = [
            Provider(
                id: UUID(),
                name: "测试服务商",
                type: .openAICompatible,
                apiURL: "https://example.invalid/v1/chat/completions",
                apiKey: "test-key",
                isEnabled: true,
                models: [model]
            )
        ]
        EngineManager.shared.selectedEngineId = model.id
        EngineManager.shared.chatEngineId = model.id
    }

    override func tearDown() async throws {
        ClipboardImageProvenance.reset()
        UserDefaults.standard.removeObject(forKey: "translation_direction")
        EngineManager.shared.providers = []
        EngineManager.shared.selectedEngineId = nil
        EngineManager.shared.chatEngineId = nil
        try? FileManager.default.removeItem(at: tempDirectory)
        try await super.tearDown()
    }

    // MARK: - #12 松手后不再直接发送：放进输入框等确认

    func testReleasingVoiceStagesTranscriptInsteadOfSending() async throws {
        fakeVoice.scriptedTranscript = " 帮我看看这段代码 "
        let sent = Counter()
        viewModel.chatStreamProvider = { _, _ in
            sent.increment()
            return AsyncThrowingStream { continuation in
                continuation.yield("好的")
                continuation.finish()
            }
        }

        viewModel.beginVoice(captureSelection: false)
        try await waitUntil { self.fakeVoice.startCount == 1 }
        XCTAssertNotNil(viewModel.voiceSecondsRemaining, "录音时应当有倒计时")

        viewModel.endVoiceAndSend()
        try await waitUntil { !self.viewModel.isTranscribing && !self.viewModel.input.isEmpty }

        XCTAssertEqual(viewModel.input, "帮我看看这段代码", "转写结果放进输入框，等用户确认")
        XCTAssertTrue(viewModel.messages.isEmpty, "松手后不再直接发出")
        XCTAssertEqual(sent.value, 0)
        XCTAssertEqual(viewModel.notice, "已识别，可修改后按 ↩ 发送")
        XCTAssertNil(viewModel.voiceSecondsRemaining)

        // 用户修改后确认（按 ↩ 会调用 send()）才会真正发出
        viewModel.input = "帮我看看这段代码（改过）"
        viewModel.send()
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "好的" } }
        XCTAssertEqual(sent.value, 1)
        XCTAssertTrue(viewModel.messages.contains { $0.role == .user && $0.content == "帮我看看这段代码（改过）" }, "发出去的是用户改过的内容")
    }

    func testEmptyTranscriptShowsVoiceErrorAndDoesNotSend() async throws {
        fakeVoice.scriptedTranscript = "   "
        let sent = Counter()
        viewModel.chatStreamProvider = { _, _ in
            sent.increment()
            return AsyncThrowingStream { continuation in continuation.finish() }
        }

        viewModel.beginVoice(captureSelection: false)
        try await waitUntil { self.fakeVoice.startCount == 1 }
        viewModel.endVoiceAndSend()
        try await waitUntil { !self.viewModel.isTranscribing && self.viewModel.voiceError != nil }

        XCTAssertEqual(viewModel.voiceError, "没听清，再按住说一次")
        XCTAssertTrue(viewModel.input.isEmpty)
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertEqual(sent.value, 0)
    }

    // MARK: - #13 / #15 上下文：发出前可见、可单独移除；文字和图片同时在就都带上

    func testStageVoiceResultKeepsContextVisibleUntilUserSends() async throws {
        let sent = Counter()
        viewModel.chatStreamProvider = { _, _ in
            sent.increment()
            return AsyncThrowingStream { continuation in
                continuation.yield("意思是这样")
                continuation.finish()
            }
        }

        viewModel.stageVoiceResult(
            spoken: "这段代码什么意思",
            captured: SelectionProvider.Capture(text: "func hello() {}"),
            reachedLimit: false
        )

        XCTAssertEqual(viewModel.input, "这段代码什么意思")
        XCTAssertEqual(viewModel.context?.text, "func hello() {}", "带上的选中文字在发出前可见")
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertEqual(sent.value, 0, "发出前还没发请求")

        // 用户看到上下文后决定不带它：移除后发送，消息里就没有选中内容
        viewModel.removeContextText()
        XCTAssertNil(viewModel.context)
        viewModel.send()
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "意思是这样" } }
        XCTAssertEqual(sent.value, 1)
        let userMessage = try XCTUnwrap(viewModel.messages.first { $0.role == .user })
        XCTAssertFalse(userMessage.content.contains("选中内容"), "移除后不再带上")
        XCTAssertEqual(userMessage.content, "这段代码什么意思")
    }

    func testContextChipsShowBothAndCanBeRemovedSeparately() {
        let image = ImageAttachment(base64: "AA==", mimeType: "image/jpeg", width: 1200, height: 800, byteCount: 180_000)
        viewModel.context = SelectionProvider.Capture(text: "选中的文字", image: image)
        XCTAssertNotNil(viewModel.context?.text)
        XCTAssertNotNil(viewModel.context?.image)

        viewModel.removeContextImage()
        XCTAssertNil(viewModel.context?.image, "只移除图片")
        XCTAssertEqual(viewModel.context?.text, "选中的文字", "文字还在")

        viewModel.context = SelectionProvider.Capture(text: "选中的文字", image: image)
        viewModel.removeContextText()
        XCTAssertNil(viewModel.context?.text, "只移除文字")
        XCTAssertNotNil(viewModel.context?.image, "图片还在")

        viewModel.context = SelectionProvider.Capture(text: "选中的文字", image: image)
        viewModel.removeContext()
        XCTAssertNil(viewModel.context)
    }

    func testReadFromPasteboardKeepsBothTextAndImage() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("KoKTests-read-\(UUID().uuidString)"))
        let tiff = makeTiff()

        // 文字 + 图片同时在剪贴板里：两者都要，不能图片优先把文字静默丢掉
        let item = NSPasteboardItem()
        item.setString("选中的文字", forType: .string)
        item.setData(tiff, forType: .tiff)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        let both = SelectionProvider.read(from: pasteboard)
        XCTAssertEqual(both.text, "选中的文字", "文字不能被静默丢掉")
        XCTAssertNotNil(both.image, "图片也要带上")
        XCTAssertFalse(both.isEmpty)

        // 只有文字
        pasteboard.clearContents()
        pasteboard.setString("只有文字", forType: .string)
        let textOnly = SelectionProvider.read(from: pasteboard)
        XCTAssertEqual(textOnly.text, "只有文字")
        XCTAssertNil(textOnly.image)

        // 只有图片
        pasteboard.clearContents()
        pasteboard.setData(tiff, forType: .tiff)
        let imageOnly = SelectionProvider.read(from: pasteboard)
        XCTAssertNil(imageOnly.text)
        XCTAssertNotNil(imageOnly.image)
    }

    // MARK: - #14 只采用 KoK 自己刚写进剪贴板的图片

    func testOnlyKokOwnClipboardImageIsAdopted() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("KoKTests-own-\(UUID().uuidString)"))
        let tiff = makeTiff()
        pasteboard.clearContents()
        pasteboard.setData(tiff, forType: .tiff)

        // 用户自己复制（或很久以前复制）的图片：不认
        XCTAssertNil(SelectionProvider.ownClipboardImage(in: pasteboard), "不是 KoK 写的图片不能被当成上下文")

        // KoK 自己写进去的图片（例如 ⌥C 截图）：认，并带上来源标签
        ClipboardImageProvenance.noteWrite(to: pasteboard, label: "截图")
        let owned = SelectionProvider.ownClipboardImage(in: pasteboard)
        XCTAssertNotNil(owned, "KoK 自己写的图片可以采用")
        XCTAssertEqual(owned?.label, "截图")

        // 剪贴板后来被别的内容改过：原归属失效
        pasteboard.clearContents()
        pasteboard.setString("别的内容", forType: .string)
        XCTAssertNil(SelectionProvider.ownClipboardImage(in: pasteboard))

        // 即便又放进一张图片，只要不是 KoK 写的，也不认
        pasteboard.clearContents()
        pasteboard.setData(tiff, forType: .tiff)
        XCTAssertNil(SelectionProvider.ownClipboardImage(in: pasteboard))
    }

    func testOwnClipboardImageCarriesLabelIntoCapture() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("KoKTests-ownlabel-\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.setData(makeTiff(), forType: .tiff)
        ClipboardImageProvenance.noteWrite(to: pasteboard, label: "截图")

        let owned = SelectionProvider.ownClipboardImage(in: pasteboard)
        let capture = SelectionProvider.Capture(text: nil, image: owned?.image, label: owned?.label)
        XCTAssertEqual(capture.label, "截图", "恢复出来的上下文带来源标签（界面 chip 显示「截图」而不是普通的「图片」）")
    }

    // MARK: - #31 倒计时与上限：到点不自动发送，停在输入框等确认

    func testVoiceCountdownMath() {
        XCTAssertEqual(VoiceCountdown.remainingSeconds(max: 60, elapsed: 0), 60)
        XCTAssertEqual(VoiceCountdown.remainingSeconds(max: 60, elapsed: 0.2), 60, "向上取整")
        XCTAssertEqual(VoiceCountdown.remainingSeconds(max: 60, elapsed: 45.2), 15)
        XCTAssertEqual(VoiceCountdown.remainingSeconds(max: 60, elapsed: 50), 10)
        XCTAssertEqual(VoiceCountdown.remainingSeconds(max: 60, elapsed: 59.5), 1)
        XCTAssertEqual(VoiceCountdown.remainingSeconds(max: 60, elapsed: 60), 0)
        XCTAssertEqual(VoiceCountdown.remainingSeconds(max: 60, elapsed: 61), 0)

        XCTAssertFalse(VoiceCountdown.isNearLimit(remainingSeconds: 11))
        XCTAssertTrue(VoiceCountdown.isNearLimit(remainingSeconds: 10))
        XCTAssertTrue(VoiceCountdown.isNearLimit(remainingSeconds: 0))
        XCTAssertEqual(VoiceCountdown.remainingText(remainingSeconds: 45), "还可说 45s")
        XCTAssertTrue(VoiceCountdown.warningText(remainingSeconds: 5).contains("快到上限了"))
    }

    func testVoiceReachingLimitStagesInsteadOfAutoSending() async throws {
        viewModel.voiceMaxSeconds = 1
        fakeVoice.scriptedTranscript = "很长的一段话"
        let sent = Counter()
        viewModel.chatStreamProvider = { _, _ in
            sent.increment()
            return AsyncThrowingStream { continuation in continuation.finish() }
        }

        viewModel.beginVoice(captureSelection: false)
        // 到了上限：结束录音、把识别结果放进输入框，不自动发送
        try await waitUntil({ !self.viewModel.isTranscribing && self.viewModel.input == "很长的一段话" }, timeout: 6)

        XCTAssertTrue(viewModel.messages.isEmpty, "到上限不自动发送")
        XCTAssertEqual(sent.value, 0)
        XCTAssertEqual(fakeVoice.finishCount, 1)
        XCTAssertEqual(viewModel.notice, "已到 1 秒上限，识别结果已放进输入框，按 ↩ 发送")
        XCTAssertNil(viewModel.voiceSecondsRemaining)
    }

    // MARK: - #32 语音进行期间的全局 Esc 监听

    func testVoiceEscapeMonitorOnlyReactsToEscapeAndStopsAfterHit() {
        var installedHandler: ((NSEvent) -> Void)?
        var installCount = 0
        var removeCount = 0
        let monitor = makeRetainedMonitor(
            install: { handler in
                installCount += 1
                installedHandler = handler
                return "token" as NSString
            },
            remove: { _ in removeCount += 1 }
        )

        var cancelled = 0
        monitor.start { cancelled += 1 }
        XCTAssertTrue(monitor.isMonitoring)
        XCTAssertEqual(installCount, 1)

        // 不是 Esc：不取消，继续监听
        installedHandler?(keyEvent(keyCode: 0))
        XCTAssertEqual(cancelled, 0, "不是 Esc 不取消")
        XCTAssertTrue(monitor.isMonitoring)

        // Esc：取消一次，并自动卸掉监听
        installedHandler?(keyEvent(keyCode: 53))
        XCTAssertEqual(cancelled, 1, "Esc 取消这次语音")
        XCTAssertFalse(monitor.isMonitoring, "取消之后自动卸掉监听")
        XCTAssertEqual(removeCount, 1)

        // 卸掉之后再按 Esc 不会再回调
        installedHandler?(keyEvent(keyCode: 53))
        XCTAssertEqual(cancelled, 1)
    }

    func testVoiceEscapeMonitorStopRemovesMonitor() {
        var removeCount = 0
        let monitor = makeRetainedMonitor(
            install: { _ in "token" as NSString },
            remove: { _ in removeCount += 1 }
        )
        monitor.start {}
        XCTAssertTrue(monitor.isMonitoring)

        monitor.stop()
        XCTAssertFalse(monitor.isMonitoring)
        XCTAssertEqual(removeCount, 1)

        monitor.stop()
        XCTAssertEqual(removeCount, 1, "重复 stop 不会重复移除")
    }

    // MARK: - 辅助

    /// VoiceEscapeMonitor 是默认 MainActor 隔离的类。同步测试方法里没有 task 上下文，
    /// 方法结束时释放它会撞上隔离析构的运行时问题（同 HotKeyManager）。
    /// 这些用例只需要活着的实例，所以让它们活到进程结束。
    private static var retainedMonitors: [VoiceEscapeMonitor] = []

    private func makeRetainedMonitor(
        install: @escaping (@escaping (NSEvent) -> Void) -> Any?,
        remove: @escaping (Any) -> Void
    ) -> VoiceEscapeMonitor {
        let monitor = VoiceEscapeMonitor(install: install, remove: remove)
        Self.retainedMonitors.append(monitor)
        return monitor
    }

    private func makeTiff() -> Data {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 4, height: 4).fill()
        image.unlockFocus()
        return image.tiffRepresentation!
    }

    private func keyEvent(keyCode: UInt16) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        timeout: TimeInterval = 3,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("等待条件超时", file: file, line: line)
    }
}
