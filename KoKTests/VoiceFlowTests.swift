//
//  VoiceFlowTests.swift
//  KoKTests
//
//  第 3 轮第二段：按住说话提问链路的手感（#12 #13 #14 #15 #31 #32）。
//
//  - #12 语音提问识别后默认直接发送；关闭自动发送时放进输入框，用户可修改 / 取消，确认后按 ↩ 发送
//  - #13 带上的上下文（选中文字 / 图片）在发出前可见，可单独移除
//  - #14 只采用 KoK 自己刚写进剪贴板的图片；很久以前复制的图片不会被带上
//  - #15 选中文字与图片同时存在时两者都带上
//  - #31 录音有倒计时；到 60 秒上限同样按是否自动发送处理
//  - #32 语音进行期间用全局 Esc 监听取消（只认 Esc，命中一次后自动卸掉）
//
//  测试不联网（注入流来源），不碰麦克风（注入 FakeVoice），
//  不触发系统权限弹窗（permission 闭包注入），不碰用户数据（临时目录 + 命名剪贴板）。
//  旧用例在 setUp 里固定关闭自动发送，覆盖“放进输入框等确认”的路径；
//  直接发送的用例单独把这个开关打开。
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
        var startError: Error?
        private(set) var startCount = 0
        private(set) var finishCount = 0
        private(set) var cancelCount = 0

        func start(localeIdentifier: String, contextualStrings: [String]) async throws {
            startCount += 1
            if let startError { throw startError }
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

    /// 假的全局 Esc 监听：记录安装 / 卸载次数，绝不碰 NSEvent 真实全局监听
    nonisolated final class MonitorSpy {
        private(set) var installCount = 0
        private(set) var removeCount = 0
        private(set) var installedHandler: ((NSEvent) -> Void)?

        func install(_ handler: @escaping (NSEvent) -> Void) -> Any? {
            installCount += 1
            installedHandler = handler
            return "token" as NSString
        }

        func remove(_ token: Any) {
            removeCount += 1
        }
    }

    private var tempDirectory: URL!
    private var store: ResultStore!
    private var fakeVoice: FakeVoice!
    private var viewModel: ChatViewModel!

    override func setUp() async throws {
        try await super.setUp()
        UserDefaults.standard.removeObject(forKey: "translation_direction")
        UserDefaults.standard.set(false, forKey: "voice_chat_auto_send")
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
        UserDefaults.standard.removeObject(forKey: "voice_chat_auto_send")
        EngineManager.shared.providers = []
        EngineManager.shared.selectedEngineId = nil
        EngineManager.shared.chatEngineId = nil
        try? FileManager.default.removeItem(at: tempDirectory)
        try await super.tearDown()
    }

    // MARK: - #12 语音提问：直接发送 / 关闭自动发送时放进输入框等确认

    func testInterruptedQuestionIsNotAutoSentAndRemainsEditable() {
        UserDefaults.standard.set(true, forKey: "voice_chat_auto_send")
        fakeVoice.errorMessage = "连接中断"
        viewModel.stageVoiceResult(spoken: "只识别了半句", captured: nil, reachedLimit: false)
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertEqual(viewModel.input, "只识别了半句")
        XCTAssertEqual(viewModel.voiceError, "连接中断")
        viewModel.cancelVoiceSession()
        XCTAssertEqual(viewModel.input, "只识别了半句")
    }

    func testEmptyFinalDoesNotErasePartialTranscript() async {
        let service = VoiceInputService()
        service.debugConfigure(transcript: "Hello，周五见", level: 0.3)
        let text = await service.finishSession { " \n" }
        XCTAssertEqual(text, "Hello，周五见")
        XCTAssertNotNil(service.errorMessage)
        XCTAssertEqual(service.audioLevel, 0)
    }

    func testLateResultAfterCancelCannotOverwriteNewSession() async {
        let service = VoiceInputService()
        service.debugConfigure(transcript: "第一轮部分内容", level: 0.3)
        let text = await service.finishSession {
            service.cancel()
            service.debugConfigure(transcript: "新一轮", level: 0.6)
            return "第一轮迟到的结果"
        }
        XCTAssertTrue(text.isEmpty)
        XCTAssertEqual(service.transcript, "新一轮")
        XCTAssertEqual(service.audioLevel, 0.6)
        XCTAssertNil(service.errorMessage)
    }

    func testFinishedTextCanCorrectInterimTranscript() async {
        let service = VoiceInputService()
        service.debugConfigure(transcript: "一长段被识别器更正的临时文本", level: 0.1)
        let text = await service.finishSession { "  更正后  " }
        XCTAssertEqual(text, "更正后")
        XCTAssertEqual(service.transcript, "更正后")
        XCTAssertNil(service.errorMessage)
    }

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

    func testReleasingVoiceAutoSendsWhenEnabled() async throws {
        UserDefaults.standard.set(true, forKey: "voice_chat_auto_send")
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
        viewModel.endVoiceAndSend()
        try await waitUntil {
            !self.viewModel.isStreaming
                && self.viewModel.messages.contains { $0.content == "好的" }
        }

        XCTAssertEqual(sent.value, 1)
        XCTAssertTrue(viewModel.input.isEmpty, "直接发送后输入框清空")
        XCTAssertNil(viewModel.notice)
        XCTAssertTrue(viewModel.messages.contains { $0.role == .user && $0.content == "帮我看看这段代码" })
        XCTAssertFalse(viewModel.isTranscribing)
    }

    func testAutoSendVoiceQuestionCarriesSelectedContext() async throws {
        UserDefaults.standard.set(true, forKey: "voice_chat_auto_send")
        let sent = Counter()
        viewModel.chatStreamProvider = { _, _ in
            sent.increment()
            return AsyncThrowingStream { continuation in
                continuation.yield("明白")
                continuation.finish()
            }
        }

        viewModel.stageVoiceResult(
            spoken: "这段代码什么意思",
            captured: SelectionProvider.Capture(text: "func hello() {}"),
            reachedLimit: false
        )

        XCTAssertNil(viewModel.context, "自动发出后 context 已被消费")
        let userMessage = try XCTUnwrap(viewModel.messages.first { $0.role == .user })
        XCTAssertTrue(userMessage.content.contains("func hello() {}"), "选中的内容随语音一起发出")
        XCTAssertTrue(userMessage.content.contains("这段代码什么意思"))
        try await waitUntil {
            !self.viewModel.isStreaming
                && self.viewModel.messages.contains { $0.content == "明白" }
        }
        XCTAssertEqual(sent.value, 1)
    }

    func testAutoSendFallsBackToInputWithoutChatEngine() {
        UserDefaults.standard.set(true, forKey: "voice_chat_auto_send")
        EngineManager.shared.providers = []

        viewModel.stageVoiceResult(
            spoken: "没有引擎时的话",
            captured: nil,
            reachedLimit: false
        )

        XCTAssertEqual(viewModel.input, "没有引擎时的话", "发送失败时仍保留转写，避免丢话")
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.notice, "已识别，可修改后按 ↩ 发送")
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

    func testAttachScreenshotReplacesContextWithImage() {
        let image = ImageAttachment(
            base64: "AA==",
            mimeType: "image/jpeg",
            width: 1200,
            height: 800,
            byteCount: 180_000
        )
        viewModel.context = SelectionProvider.Capture(text: "之前的选区")
        viewModel.input = "保留草稿"

        viewModel.attachScreenshot(image)

        XCTAssertEqual(viewModel.context?.image, image)
        XCTAssertNil(viewModel.context?.text, "截图作为上下文时替换掉旧选区")
        XCTAssertEqual(viewModel.context?.label, "截图")
        XCTAssertEqual(viewModel.input, "保留草稿")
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

    // MARK: - #31 倒计时与上限：按自动发送设置处理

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

    func testVoiceAtLimitAutoSendsWhenEnabled() async throws {
        UserDefaults.standard.set(true, forKey: "voice_chat_auto_send")
        viewModel.voiceMaxSeconds = 1
        fakeVoice.scriptedTranscript = "很长的一段话"
        let sent = Counter()
        viewModel.chatStreamProvider = { _, _ in
            sent.increment()
            return AsyncThrowingStream { continuation in
                continuation.yield("收到")
                continuation.finish()
            }
        }

        viewModel.beginVoice(captureSelection: false)
        try await waitUntil({
            !self.viewModel.isStreaming
                && self.viewModel.messages.contains { $0.content == "收到" }
        }, timeout: 6)

        XCTAssertEqual(sent.value, 1)
        XCTAssertTrue(viewModel.messages.contains { $0.role == .user && $0.content == "很长的一段话" })
        XCTAssertTrue(viewModel.input.isEmpty)
        XCTAssertNil(viewModel.notice)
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

    // MARK: - #32 / #12 返工：控制器接线层与待确认取消

    func testVoiceEscapeMonitorInstalledWhenRecordingAndRemovedWhenFinished() async throws {
        let spy = MonitorSpy()
        let monitor = makeRetainedMonitor(install: spy.install, remove: spy.remove)
        _ = makeController(monitor: monitor)
        XCTAssertFalse(monitor.isMonitoring, "语音之外不得装有全局监听")
        XCTAssertEqual(spy.installCount, 0)

        fakeVoice.scriptedTranscript = "这一句"
        viewModel.beginVoice(captureSelection: false)
        XCTAssertTrue(monitor.isMonitoring, "一开始录音就装上全局 Esc 监听")
        XCTAssertEqual(spy.installCount, 1)

        viewModel.endVoiceAndSend()
        XCTAssertTrue(viewModel.isTranscribing)
        XCTAssertTrue(monitor.isMonitoring, "收尾阶段监听保持")
        XCTAssertEqual(spy.installCount, 1, "录音 → 收尾不重复安装")
        XCTAssertEqual(spy.removeCount, 0)

        try await waitUntil { !self.viewModel.isTranscribing }
        XCTAssertFalse(monitor.isMonitoring, "正常结束后监听必须卸掉")
        XCTAssertEqual(spy.removeCount, 1)
        XCTAssertEqual(spy.installCount, 1)
    }

    func testVoiceEscapeMonitorRemovedWhenVoiceStartThrows() async throws {
        let spy = MonitorSpy()
        let monitor = makeRetainedMonitor(install: spy.install, remove: spy.remove)
        _ = makeController(monitor: monitor)
        fakeVoice.startError = NSError(domain: "KoKTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "没有可用的麦克风"])

        viewModel.beginVoice(captureSelection: false)
        XCTAssertTrue(monitor.isMonitoring)

        try await waitUntil { !self.viewModel.isListening && self.viewModel.voiceError != nil }
        XCTAssertFalse(monitor.isMonitoring, "启动报错后监听必须卸掉")
        XCTAssertEqual(spy.removeCount, 1)
        XCTAssertEqual(spy.installCount, 1)
    }

    func testVoiceEscapeMonitorRemovedWhenPermissionDenied() async throws {
        let spy = MonitorSpy()
        let monitor = makeRetainedMonitor(install: spy.install, remove: spy.remove)
        _ = makeController(monitor: monitor)
        viewModel.voicePermissionCheck = { true }
        viewModel.voicePermissionRequest = { (microphone: false, speech: true) }

        viewModel.beginVoice(captureSelection: false)
        XCTAssertTrue(monitor.isMonitoring)

        try await waitUntil { !self.viewModel.isListening && self.viewModel.voiceError != nil }
        XCTAssertFalse(monitor.isMonitoring, "权限被拒后监听必须卸掉")
        XCTAssertEqual(spy.removeCount, 1)
        XCTAssertEqual(spy.installCount, 1)
    }

    func testGlobalEscapeCancelsVoiceAndDoesNotLeakMonitor() {
        let spy = MonitorSpy()
        let monitor = makeRetainedMonitor(install: spy.install, remove: spy.remove)
        _ = makeController(monitor: monitor)

        viewModel.beginVoice(captureSelection: false)
        XCTAssertTrue(monitor.isMonitoring)
        let handler = spy.installedHandler

        // 不是 Esc：不取消，监听还在
        handler?(keyEvent(keyCode: 0))
        XCTAssertTrue(viewModel.isListening)
        XCTAssertTrue(monitor.isMonitoring)

        // Esc：取消这一次语音，并自动卸掉监听
        handler?(keyEvent(keyCode: 53))
        XCTAssertFalse(viewModel.isListening)
        XCTAssertFalse(viewModel.isTranscribing)
        XCTAssertFalse(monitor.isMonitoring)
        XCTAssertEqual(spy.removeCount, 1)
        XCTAssertEqual(spy.installCount, 1)

        // 卸掉之后再按 Esc（相当于别的 App 里按）：不会再触发任何取消
        let cancelsAfterStop = fakeVoice.cancelCount
        handler?(keyEvent(keyCode: 53))
        XCTAssertEqual(fakeVoice.cancelCount, cancelsAfterStop, "语音结束后不影响别的 App 的 Esc")
    }

    func testPressCancelledBeforeThresholdNeverReopensOnRelease() async throws {
        let spy = MonitorSpy()
        let monitor = makeRetainedMonitor(install: spy.install, remove: spy.remove)
        let controller = makeController(monitor: monitor)
        let initialFocus = viewModel.focusRequest
        controller.chatKeyDown()
        XCTAssertTrue(controller.hasPendingChatPress)
        controller.hideWindow()
        XCTAssertFalse(controller.hasPendingChatPress)
        try await Task.sleep(for: .milliseconds(250))
        controller.chatKeyUp()
        XCTAssertFalse(viewModel.isListening)
        XCTAssertEqual(viewModel.focusRequest, initialFocus)
        XCTAssertEqual(spy.installCount, 0)
    }

    func testEscapeDuringHeldQuestionConsumesSubsequentRelease() {
        let spy = MonitorSpy()
        let monitor = makeRetainedMonitor(install: spy.install, remove: spy.remove)
        let controller = makeController(monitor: monitor)
        controller.chatKeyDown()
        viewModel.beginVoice(captureSelection: false)
        spy.installedHandler?(keyEvent(keyCode: 53))
        let before = viewModel.focusRequest
        controller.chatKeyUp()
        XCTAssertFalse(controller.hasPendingChatPress)
        XCTAssertEqual(viewModel.focusRequest, before)
        XCTAssertFalse(viewModel.isListening)
    }

    func testClosingPanelDuringRecordingCancelsVoiceAndRemovesMonitor() {
        let spy = MonitorSpy()
        let monitor = makeRetainedMonitor(install: spy.install, remove: spy.remove)
        let controller = makeController(monitor: monitor)

        viewModel.beginVoice(captureSelection: false)
        XCTAssertTrue(monitor.isMonitoring)

        controller.hideWindow() // 点击外部 / ✕ / 新快捷键都走这里
        XCTAssertFalse(viewModel.isListening)
        XCTAssertFalse(viewModel.isTranscribing)
        XCTAssertFalse(monitor.isMonitoring, "面板关闭后监听必须卸掉")
        XCTAssertEqual(fakeVoice.cancelCount, 1, "语音进行中关闭面板要取消这次语音")
        XCTAssertEqual(spy.removeCount, 1)
    }

    func testClosingPanelWhileTranscribingCancelsAndLeavesNoResidue() async throws {
        let spy = MonitorSpy()
        let monitor = makeRetainedMonitor(install: spy.install, remove: spy.remove)
        let controller = makeController(monitor: monitor)
        fakeVoice.scriptedTranscript = "不该落进输入框"

        viewModel.beginVoice(captureSelection: false)
        try await waitUntil { self.fakeVoice.startCount == 1 }
        XCTAssertTrue(monitor.isMonitoring)

        viewModel.endVoiceAndSend()
        XCTAssertTrue(viewModel.isTranscribing)
        controller.hideWindow()
        XCTAssertFalse(viewModel.isTranscribing)
        XCTAssertFalse(viewModel.isListening)
        XCTAssertFalse(monitor.isMonitoring)

        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertTrue(viewModel.input.isEmpty, "取消后的旧收尾不会再写回输入框")
        XCTAssertNil(viewModel.notice)
        XCTAssertNil(viewModel.context)
        XCTAssertEqual(spy.removeCount, 1)
    }

    func testEscapeCancelsPendingVoiceRoundAndRestoresUserState() {
        let spy = MonitorSpy()
        let monitor = makeRetainedMonitor(install: spy.install, remove: spy.remove)
        let controller = makeController(monitor: monitor)

        viewModel.followUp(source: "原文内容", translated: "译文内容")
        let followUp = viewModel.context
        viewModel.input = "我自己打的字"

        viewModel.stageVoiceResult(
            spoken: "语音转写一句",
            captured: SelectionProvider.Capture(text: "选中的原文"),
            reachedLimit: false
        )
        XCTAssertEqual(viewModel.input, "我自己打的字\n语音转写一句", "语音要接在已有草稿后面，不能覆盖用户正在写的内容")
        XCTAssertEqual(viewModel.context?.text, "选中的原文")
        XCTAssertEqual(viewModel.notice, "已接到草稿末尾，确认后按 ↩ 发送")
        XCTAssertEqual(spy.installCount, 0, "待确认状态没有语音进行中，不装全局监听")

        controller.onEscape?()
        XCTAssertEqual(viewModel.input, "我自己打的字", "用户自己打的字不能被误清")
        XCTAssertEqual(viewModel.context?.text, followUp?.text, "从翻译卡片「追问」带进来的上下文不能被误清")
        XCTAssertEqual(viewModel.context?.label, "原文 + 译文")
        XCTAssertNil(viewModel.notice)
        XCTAssertNil(viewModel.voiceError)
        XCTAssertFalse(monitor.isMonitoring)
    }

    func testEscapeClearsPendingTranscriptContextAndNotice() {
        let spy = MonitorSpy()
        let monitor = makeRetainedMonitor(install: spy.install, remove: spy.remove)
        let controller = makeController(monitor: monitor)

        viewModel.stageVoiceResult(
            spoken: "上一句",
            captured: SelectionProvider.Capture(text: "上一轮的选区"),
            reachedLimit: false
        )
        XCTAssertEqual(viewModel.input, "上一句")
        XCTAssertEqual(viewModel.context?.text, "上一轮的选区")
        XCTAssertNotNil(viewModel.notice)

        controller.onEscape?()
        XCTAssertTrue(viewModel.input.isEmpty, "这一轮转写清掉")
        XCTAssertNil(viewModel.context, "这一轮上下文 chip 清掉")
        XCTAssertNil(viewModel.notice, "顶部提示清掉")
        XCTAssertNil(viewModel.voiceError)

        controller.openChat()
        XCTAssertTrue(viewModel.input.isEmpty, "下次打开面板不会看到上一句")
        XCTAssertNil(viewModel.context)
    }

    func testDismissingEmptyVoiceErrorAlsoClearsCapturedContext() {
        let spy = MonitorSpy()
        let monitor = makeRetainedMonitor(install: spy.install, remove: spy.remove)
        let controller = makeController(monitor: monitor)

        viewModel.stageVoiceResult(
            spoken: "   ",
            captured: SelectionProvider.Capture(text: "上一轮的选区"),
            reachedLimit: false
        )
        XCTAssertEqual(viewModel.voiceError, "没听清，再按住说一次")
        XCTAssertEqual(viewModel.context?.text, "上一轮的选区")

        controller.hideWindow()
        XCTAssertNil(viewModel.voiceError)
        XCTAssertNil(viewModel.context)
    }

    func testSecondHoldToTalkDoesNotCarryPreviousRoundContextOrTranscript() async throws {
        let spy = MonitorSpy()
        let monitor = makeRetainedMonitor(install: spy.install, remove: spy.remove)
        _ = makeController(monitor: monitor)

        viewModel.stageVoiceResult(
            spoken: "第一轮的话",
            captured: SelectionProvider.Capture(text: "第一轮的选区"),
            reachedLimit: false
        )
        XCTAssertEqual(viewModel.input, "第一轮的话")
        XCTAssertEqual(viewModel.context?.text, "第一轮的选区")

        fakeVoice.scriptedTranscript = "第二轮的话"
        viewModel.beginVoice(captureSelection: false)
        XCTAssertTrue(viewModel.input.isEmpty, "第二轮开始不带上一轮转写")
        XCTAssertNil(viewModel.context, "第二轮开始不带上一轮 chip")
        XCTAssertNil(viewModel.notice)
        XCTAssertTrue(monitor.isMonitoring)

        try await waitUntil { self.fakeVoice.startCount == 1 }
        viewModel.endVoiceAndSend()
        try await waitUntil { !self.viewModel.isTranscribing && self.viewModel.input == "第二轮的话" }
        XCTAssertEqual(viewModel.input, "第二轮的话")
        XCTAssertNil(viewModel.context)
        XCTAssertEqual(viewModel.notice, "已识别，可修改后按 ↩ 发送")
        XCTAssertFalse(monitor.isMonitoring)
    }

    // MARK: - 返工补充：上限空转写提示统一 & 未授权辅助功能时的 HUD 提示

    func testEmptyTranscriptAtLimitUsesSameHint() {
        viewModel.stageVoiceResult(spoken: "   ", captured: nil, reachedLimit: true)
        XCTAssertEqual(viewModel.voiceError, "没听清，再按住说一次")
        XCTAssertTrue(viewModel.input.isEmpty)
        XCTAssertNil(viewModel.notice)
    }

    func testVoiceHUDCopyIsHonestWhenAccessibilityIsMissing() {
        let trusted = VoiceHUDCopy.hint(accessibilityTrusted: true, listening: true)
        XCTAssertTrue(trusted.contains("Esc 取消"))
        XCTAssertFalse(trusted.contains("未授权"))

        let untrusted = VoiceHUDCopy.hint(accessibilityTrusted: false, listening: true)
        XCTAssertTrue(untrusted.contains("未授权辅助功能"))
        XCTAssertTrue(untrusted.contains("Esc 取消不可用"))
        XCTAssertTrue(untrusted.contains("✕"))
        XCTAssertNotEqual(trusted, untrusted)

        let untrustedTranscribing = VoiceHUDCopy.hint(accessibilityTrusted: false, listening: false)
        XCTAssertTrue(untrustedTranscribing.contains("Esc 取消不可用"))

        viewModel.accessibilityTrustCheck = { false }
        viewModel.isListening = true
        XCTAssertTrue(viewModel.voiceHint.contains("未授权辅助功能"))
        viewModel.accessibilityTrustCheck = { true }
        XCTAssertEqual(viewModel.voiceHint, VoiceHUDCopy.hint(accessibilityTrusted: true, listening: true))
        viewModel.isListening = false
    }

    func testVoiceHUDCopyReflectsAutoSendSetting() {
        UserDefaults.standard.set(true, forKey: "voice_chat_auto_send")
        XCTAssertEqual(
            VoiceHUDCopy.hint(accessibilityTrusted: true, listening: true, autoSend: true),
            VoiceHUDCopy.trustedListeningAutoSend
        )
        XCTAssertEqual(
            VoiceHUDCopy.hint(accessibilityTrusted: true, listening: false, autoSend: true),
            VoiceHUDCopy.trustedTranscribingAutoSend
        )
        viewModel.accessibilityTrustCheck = { true }
        viewModel.isListening = true
        XCTAssertTrue(viewModel.voiceHint.contains("直接发送"))
        XCTAssertTrue(viewModel.voiceListeningPrompt.contains("直接发送"))
        XCTAssertTrue(viewModel.voiceTranscribingPrompt.contains("发送"))

        UserDefaults.standard.set(false, forKey: "voice_chat_auto_send")
        XCTAssertTrue(viewModel.voiceHint.contains("确认发送"))
        XCTAssertTrue(viewModel.voiceListeningPrompt.contains("确认发送"))
        viewModel.isListening = false
    }

    // MARK: - 辅助

    /// VoiceEscapeMonitor / ChatPanelController 都是默认 MainActor 隔离的类。
    /// 同步测试方法里没有 task 上下文，方法结束时释放它们会撞上隔离析构的运行时问题
    /// （同 HotKeyManager）。这些用例只需要活着的实例，所以让它们活到进程结束。
    private static var retainedMonitors: [VoiceEscapeMonitor] = []
    private static var retainedControllers: [ChatPanelController] = []

    private func makeRetainedMonitor(
        install: @escaping (@escaping (NSEvent) -> Void) -> Any?,
        remove: @escaping (Any) -> Void
    ) -> VoiceEscapeMonitor {
        let monitor = VoiceEscapeMonitor(install: install, remove: remove)
        Self.retainedMonitors.append(monitor)
        return monitor
    }

    /// 控制器接线层：只装对 viewModel 的订阅与回调，不创建真实面板、不装系统监听
    private func makeController(monitor: VoiceEscapeMonitor) -> ChatPanelController {
        let controller = ChatPanelController(viewModel: viewModel, voiceEscapeMonitor: monitor)
        Self.retainedControllers.append(controller)
        return controller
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
