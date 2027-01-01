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

    func testMicrophoneButtonIgnoresEarlyAndDuplicateFinishEvents() async throws {
        viewModel.voiceAutoSendCheck = { true }
        fakeVoice.scriptedTranscript = "确认会议时间"
        let sent = Counter()
        viewModel.chatStreamProvider = { _, _ in
            sent.increment()
            return AsyncThrowingStream { continuation in
                continuation.yield("已确认")
                continuation.finish()
            }
        }
        viewModel.beginVoice(captureSelection: false, trigger: .microphoneButton)
        XCTAssertTrue(viewModel.showsVoiceFinishButton)
        XCTAssertFalse(viewModel.canFinishButtonRecording)
        viewModel.endVoiceAndSend(reason: .finishButton)
        XCTAssertTrue(viewModel.isListening)
        try await waitUntil { self.viewModel.canFinishButtonRecording }
        XCTAssertTrue(viewModel.voiceHint.contains("结束后自动发送"))
        XCTAssertFalse(viewModel.voiceListeningPrompt.contains("松开"))
        viewModel.endVoiceAndSend(reason: .released)
        XCTAssertTrue(viewModel.isListening, "普通松手不应结束点击发起的语音")
        viewModel.endVoiceAndSend(reason: .finishButton)
        XCTAssertFalse(viewModel.showsVoiceFinishButton)
        viewModel.endVoiceAndSend(reason: .finishButton)
        viewModel.endVoiceAndSend(reason: .released)
        try await waitUntil { self.viewModel.messages.contains { $0.content == "已确认" } }
        XCTAssertEqual(fakeVoice.finishCount, 1)
        XCTAssertEqual(sent.value, 1)
    }

    func testMicrophoneButtonAppendsToPendingDraftAndKeepsSelection() async throws {
        viewModel.stageVoiceResult(spoken: "原有草稿", captured: .init(text: "客户消息"), reachedLimit: false)
        viewModel.voiceAutoSendCheck = { true }
        fakeVoice.scriptedTranscript = "另补充一点"
        viewModel.beginVoice(captureSelection: false, trigger: .microphoneButton)
        try await waitUntil { self.viewModel.canFinishButtonRecording }
        XCTAssertTrue(viewModel.voiceHint.contains("先核对"))
        viewModel.endVoiceAndSend(reason: .finishButton)
        try await waitUntil { !self.viewModel.isTranscribing }
        XCTAssertEqual(viewModel.input, "原有草稿\n另补充一点")
        XCTAssertEqual(viewModel.context?.text, "客户消息")
        XCTAssertTrue(viewModel.messages.isEmpty)
    }

    func testMicrophoneCancelAndNextHoldCannotEndEachOther() async throws {
        fakeVoice.scriptedTranscript = "保留本次"
        viewModel.beginVoice(captureSelection: false, trigger: .microphoneButton)
        try await waitUntil { self.viewModel.canFinishButtonRecording }
        viewModel.cancelVoice()
        viewModel.beginVoice(captureSelection: false, command: .newTask)
        try await waitUntil { self.fakeVoice.isRecording }
        XCTAssertFalse(viewModel.showsVoiceFinishButton)
        viewModel.endVoiceAndSend(reason: .finishButton)
        XCTAssertTrue(viewModel.isListening)
        XCTAssertEqual(fakeVoice.finishCount, 0)
        viewModel.endVoiceAndSend()
        try await waitUntil { !self.viewModel.isTranscribing }
        XCTAssertEqual(fakeVoice.finishCount, 1)
        XCTAssertEqual(viewModel.input, "保留本次")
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

    func testFnHoldIsSingleRequestWithCommandRulesAndNoUnrelatedHistory() async throws {
        viewModel.voiceAutoSendCheck = { true }
        var payloads: [[ChatMessage]] = []
        viewModel.chatStreamProvider = { _, messages in
            payloads.append(messages)
            return AsyncThrowingStream { $0.yield("一段回复"); $0.finish() }
        }
        viewModel.input = "其他应用中的旧问题"
        XCTAssertTrue(viewModel.send())
        try await waitUntil { !self.viewModel.isStreaming }
        let spy = MonitorSpy()
        let panel = makeController(monitor: makeRetainedMonitor(install: spy.install, remove: spy.remove))
        let key = FnPress()
        fakeVoice.scriptedTranscript = "给客户写邮件，周四，不对周五，不能承诺正式版"
        key.begin(after: .milliseconds(8), tap: { XCTFail("不能听写") },
                  hold: { panel.beginFnCommand(at: .zero) },
                  finish: { panel.endFnCommand(cancelled: $0) })
        try await waitUntil { self.fakeVoice.isRecording }
        XCTAssertTrue(panel.hasPendingChatPress)
        XCTAssertTrue(viewModel.voiceHint.contains("Fn"))
        panel.chatKeyDown()
        panel.chatKeyUp()
        XCTAssertTrue(viewModel.isListening)
        key.end()
        key.end()
        try await waitUntil { !self.viewModel.isTranscribing && !self.viewModel.isStreaming }
        XCTAssertEqual(fakeVoice.startCount, 1)
        XCTAssertEqual(fakeVoice.finishCount, 1)
        XCTAssertEqual(payloads.count, 2)
        let payload = try XCTUnwrap(payloads.last)
        XCTAssertEqual(payload.filter { $0.role == .user }.map(\.content), [fakeVoice.scriptedTranscript])
        XCTAssertTrue(payload.first?.content.contains("口述指令") == true)
        XCTAssertFalse(panel.hasPendingChatPress)
        viewModel.input = "再简短一点"
        XCTAssertTrue(viewModel.send())
        try await waitUntil { !self.viewModel.isStreaming }
        XCTAssertFalse(payloads.last?.first?.content.contains("口述指令") == true)
        XCTAssertEqual(payloads.last?.filter { $0.role == .user }.count, 2)
    }

    func testFnSelectedTextAndManualConfirmationUseOnePrompt() async throws {
        var requests = [[ChatMessage]]()
        viewModel.chatStreamProvider = { _, messages in
            requests.append(messages)
            return AsyncThrowingStream { $0.yield("收到"); $0.finish() }
        }
        let spy = MonitorSpy()
        let panel = makeController(monitor: makeRetainedMonitor(install: spy.install, remove: spy.remove))
        viewModel.startShortcutSelection { .init(text: "周五能否上线？") }
        fakeVoice.scriptedTranscript = "帮我回复，只能交测试版"
        XCTAssertTrue(panel.beginFnCommand(at: .zero))
        try await waitUntil { self.fakeVoice.isRecording && !self.viewModel.checkingSelection }
        panel.endFnCommand(cancelled: false)
        try await waitUntil { !self.viewModel.isTranscribing }
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(viewModel.input, fakeVoice.scriptedTranscript)
        XCTAssertEqual(viewModel.context?.text, "周五能否上线？")
        XCTAssertTrue(viewModel.send())
        try await waitUntil { !self.viewModel.isStreaming }
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(requests.first?.first?.content.contains("口述指令") == true)
        XCTAssertEqual(requests.first?.last?.parts, [.text("【选中内容】\n周五能否上线？\n\n"), .text(fakeVoice.scriptedTranscript)])
    }

    func testFnReleasedDuringPreparationDoesNotStartLateOrSubmit() async throws {
        let spy = MonitorSpy()
        let panel = makeController(monitor: makeRetainedMonitor(install: spy.install, remove: spy.remove))
        viewModel.voiceAutoSendCheck = { true }
        viewModel.input = "原来的草稿"
        viewModel.startShortcutSelection { .init(text: "要回复的内容") }
        fakeVoice.transcript = "上一次录音的识别结果"
        fakeVoice.scriptedTranscript = "松开之后的话"
        XCTAssertTrue(panel.beginFnCommand(at: .zero))
        panel.endFnCommand(cancelled: false)
        try await waitUntil { !panel.hasPendingChatPress && !self.viewModel.checkingSelection && !self.viewModel.isTranscribing }
        XCTAssertFalse(viewModel.isListening)
        XCTAssertEqual(fakeVoice.startCount, 0)
        XCTAssertEqual(fakeVoice.finishCount, 0)
        XCTAssertEqual(viewModel.input, "原来的草稿")
        XCTAssertEqual(viewModel.context?.text, "要回复的内容")
        XCTAssertNotNil(viewModel.voiceError)
        XCTAssertTrue(viewModel.messages.isEmpty)
    }

    func testFnFollowUpKeepsVisibleDraftAndSourceWhenAddingDetail() async throws {
        viewModel.stageVoiceResult(spoken: "帮我回复", captured: .init(text: "明天几点见？"), reachedLimit: false)
        viewModel.voiceAutoSendCheck = { true }
        fakeVoice.scriptedTranscript = "补充一句，下午两点"
        viewModel.beginVoice(captureSelection: false, command: .followUp)
        try await waitUntil { self.fakeVoice.isRecording }
        viewModel.endVoiceAndSend()
        try await waitUntil { !self.viewModel.isTranscribing }
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertEqual(viewModel.input, "帮我回复\n补充一句，下午两点")
        XCTAssertEqual(viewModel.context?.text, "明天几点见？")
        XCTAssertNil(viewModel.voiceCommand)
        viewModel.cancelVoiceSession()
        XCTAssertEqual(viewModel.input, "帮我回复")
    }

    func testFnHoverNeedsReviewThenSendsJustOneImageAndOneRequest() async throws {
        let image = try ActionReference(data: makeTiff()).attachment
        viewModel.voiceAutoSendCheck = { true }
        var requests = [[ChatMessage]]()
        viewModel.chatStreamProvider = { _, messages in
            requests.append(messages)
            return AsyncThrowingStream { $0.yield("收到"); $0.finish() }
        }
        let spy = MonitorSpy()
        let panel = makeController(monitor: makeRetainedMonitor(install: spy.install, remove: spy.remove))
        viewModel.startShortcutSelection { .init(image: image, needsImageReview: true) }
        fakeVoice.scriptedTranscript = "提取图中文字"
        XCTAssertTrue(panel.beginFnCommand(at: .zero))
        try await waitUntil { self.fakeVoice.isRecording && !self.viewModel.checkingSelection }
        XCTAssertTrue(viewModel.voiceHint.contains("核对"))
        panel.endFnCommand(cancelled: false)
        try await waitUntil { !self.viewModel.isTranscribing }
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(viewModel.context?.image, image)
        XCTAssertTrue(viewModel.send())
        try await waitUntil { !self.viewModel.isStreaming }
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(requests.first?.first?.content.contains("口述指令") == true)
        XCTAssertEqual(requests.first?.last?.parts, [.image(image), .text(fakeVoice.scriptedTranscript)])
    }

    func testFnReferencesDistinguishFreeQuestionsFromMissingMaterial() {
        XCTAssertNil(ChatViewModel.missingMaterialHint(for: "怎么在 Mac 上截图？", command: .newTask))
        XCTAssertNil(ChatViewModel.missingMaterialHint(for: "写个压缩图片的脚本", command: .newTask))
        XCTAssertNotNil(ChatViewModel.missingMaterialHint(for: "提取图片里的文字", command: .newTask))
        XCTAssertNotNil(ChatViewModel.missingMaterialHint(for: "帮我回复。", command: .newTask))
        XCTAssertNotNil(ChatViewModel.missingMaterialHint(for: "帮我润色这段话", command: .newTask))
        XCTAssertNil(ChatViewModel.missingMaterialHint(for: "再润色这段话", command: .followUp))
    }

    func testFnMissingTextNeverSilentlyRunsCommand() async throws {
        viewModel.voiceAutoSendCheck = { true }
        fakeVoice.scriptedTranscript = "改写这段文字，不要改数字"
        viewModel.chatStreamProvider = { _, _ in
            XCTFail("未读到所指材料时保留草稿")
            return AsyncThrowingStream { $0.finish() }
        }
        viewModel.startShortcutSelection { .init(failure: .timeout) }
        viewModel.beginVoice(captureSelection: false, command: .newTask)
        try await waitUntil { self.fakeVoice.isRecording }
        viewModel.endVoiceAndSend()
        try await waitUntil { !self.viewModel.isTranscribing }
        XCTAssertEqual(viewModel.input, fakeVoice.scriptedTranscript)
        XCTAssertNil(viewModel.context)
        XCTAssertNotNil(viewModel.selectionHint)
        XCTAssertTrue(viewModel.messages.isEmpty)
    }

    func testQuestionAreaPreservesTextAndTypedDraftWithoutUsingClipboard() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("保留剪贴板", forType: .string)
        let version = board.changeCount
        viewModel.pasteboard = board
        let old = try ActionReference(data: makeTiff()).attachment
        let sample = try ActionImage.sample(.readText)
        let new = try XCTUnwrap(ImageEncoder.encode(NSImage(cgImage: sample, size: .zero)))
        XCTAssertNotEqual(old, new)
        viewModel.input = "比较报价"
        XCTAssertEqual(viewModel.questionAreaTitle, "框选补图")
        viewModel.context = .init(text: "旧报价", image: old, truncated: true,
                                  copyVersion: version, needsImageReview: true)
        XCTAssertEqual(viewModel.questionAreaTitle, "框选换图")
        let rect = CGRect(x: -200, y: 20, width: 120, height: 60)
        try await viewModel.chooseQuestionArea {
            XCTAssertTrue(self.viewModel.choosingQuestionArea)
            XCTAssertFalse(self.viewModel.canChooseQuestionArea)
            XCTAssertFalse(self.viewModel.canSend)
            XCTAssertFalse(self.viewModel.send())
            return .init(image: new, screenRect: rect)
        }
        XCTAssertTrue(viewModel.canChooseQuestionArea)
        XCTAssertEqual(viewModel.context?.image, new)
        XCTAssertEqual(viewModel.context?.text, "旧报价")
        XCTAssertEqual(viewModel.context?.screenRect, rect)
        XCTAssertTrue(viewModel.context?.truncated == true)
        XCTAssertNil(viewModel.context?.copyVersion)
        XCTAssertNil(viewModel.selectionHint)
        XCTAssertEqual(viewModel.input, "比较报价")
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertEqual(board.changeCount, version)
        XCTAssertEqual(board.string(forType: .string), "保留剪贴板")
    }

    func testQuestionAreaCancelOrFailureKeepsPendingVoiceAndPreviousImage() async throws {
        let original = try ActionReference(data: makeTiff()).attachment
        viewModel.startShortcutSelection { .init(image: original, label: "悬停图片", needsImageReview: true) }
        await viewModel.finishShortcutTap()
        viewModel.stageVoiceResult(spoken: "比较两张图", captured: nil, reachedLimit: false)
        let previous = viewModel.context
        let hint = viewModel.selectionHint
        for reason in [ScreenshotCapture.CaptureError.cancelled, .permissionDenied, .failed("截取失败")] {
            do {
                try await viewModel.chooseQuestionArea { throw reason }
                XCTFail("应把取消或错误交给面板处理")
            } catch is ScreenshotCapture.CaptureError { }
            XCTAssertEqual(viewModel.context, previous)
            XCTAssertEqual(viewModel.selectionHint, hint)
            XCTAssertEqual(viewModel.input, "比较两张图")
            XCTAssertTrue(viewModel.messages.isEmpty)
            XCTAssertTrue(viewModel.canChooseQuestionArea)
        }
    }

    func testQuestionAreaIgnoresLateBitmapAfterPanelCloses() async throws {
        let image = try ActionReference(data: makeTiff()).attachment
        viewModel.input = "别丢这段话"
        let operation = Task { @MainActor in
            try await self.viewModel.chooseQuestionArea {
                try? await Task.sleep(for: .milliseconds(200))
                return .init(image: image)
            }
        }
        try await waitUntil { self.viewModel.choosingQuestionArea }
        operation.cancel()
        do {
            try await operation.value
            XCTFail("已关闭的面板不能接受迟到的图片")
        } catch is CancellationError { }
        XCTAssertNil(viewModel.context)
        XCTAssertEqual(viewModel.input, "别丢这段话")
        XCTAssertTrue(viewModel.canChooseQuestionArea)
    }

    func testFnManualImageAfterMissKeepsInstructionAndStartsFreshTopic() async throws {
        viewModel.voiceAutoSendCheck = { true }
        var requests = [[ChatMessage]]()
        viewModel.chatStreamProvider = { _, messages in
            requests.append(messages)
            return AsyncThrowingStream { $0.yield("收到"); $0.finish() }
        }
        viewModel.input = "上个任务"
        XCTAssertTrue(viewModel.send())
        try await waitUntil { !self.viewModel.isStreaming }
        fakeVoice.scriptedTranscript = "描述这张图"
        viewModel.beginVoice(captureSelection: false, command: .newTask)
        try await waitUntil { self.fakeVoice.isRecording }
        viewModel.endVoiceAndSend()
        try await waitUntil { !self.viewModel.isTranscribing }
        XCTAssertNotNil(viewModel.selectionHint)
        XCTAssertEqual(requests.count, 1)
        let image = try ActionReference(data: makeTiff()).attachment
        try await viewModel.chooseQuestionArea { .init(image: image) }
        XCTAssertEqual(viewModel.input, fakeVoice.scriptedTranscript)
        XCTAssertEqual(requests.count, 1, "框选完成不能自动发送")
        XCTAssertTrue(viewModel.send())
        try await waitUntil { !self.viewModel.isStreaming }
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.last?.filter { $0.role == .user }.count, 1)
        XCTAssertTrue(requests.last?.first?.content.contains("口述指令") == true)
        XCTAssertEqual(requests.last?.last?.parts, [.image(image), .text(fakeVoice.scriptedTranscript)])
    }

    func testFnCancellationKeepsDraftAndCannotBeResubmittedByKeyUp() async throws {
        let spy = MonitorSpy()
        let panel = makeController(monitor: makeRetainedMonitor(install: spy.install, remove: spy.remove))
        viewModel.voiceAutoSendCheck = { true }
        viewModel.input = "草稿"
        fakeVoice.scriptedTranscript = "不能提交"
        for escape in [false, true] {
            XCTAssertTrue(panel.beginFnCommand(at: .zero))
            try await waitUntil { self.fakeVoice.isRecording }
            if escape { spy.installedHandler?(keyEvent(keyCode: 53)) }
            else { panel.endFnCommand(cancelled: true) }
            panel.endFnCommand(cancelled: false)
            XCTAssertFalse(panel.hasPendingChatPress)
            XCTAssertFalse(viewModel.isListening)
            XCTAssertFalse(viewModel.isTranscribing)
            XCTAssertEqual(viewModel.input, "草稿")
            XCTAssertTrue(viewModel.messages.isEmpty)
        }
        XCTAssertEqual(fakeVoice.finishCount, 0)
    }

    func testTapAndHoldUseThePressedSelectionOnce() async throws {
        let image = try ActionReference(data: makeTiff())
        let calls = Counter()
        viewModel.startShortcutSelection {
            calls.increment()
            return .init(image: image.attachment, actionReference: image, label: "点选图片")
        }
        XCTAssertTrue(viewModel.checkingSelection)
        viewModel.input = "现在能发送吗"
        XCTAssertFalse(viewModel.send())
        viewModel.input = ""
        await viewModel.finishShortcutTap()
        XCTAssertFalse(viewModel.checkingSelection)
        XCTAssertEqual(viewModel.context?.image, image.attachment)
        XCTAssertNil(viewModel.context?.actionReference)
        XCTAssertTrue(viewModel.messages.isEmpty)
        viewModel.removeContextImage()
        XCTAssertNil(viewModel.context)

        viewModel.voiceAutoSendCheck = { true }
        fakeVoice.scriptedTranscript = "这张图是什么"
        let sent = Counter()
        viewModel.chatStreamProvider = { _, _ in
            sent.increment()
            return AsyncThrowingStream { $0.yield("已收到"); $0.finish() }
        }
        viewModel.startShortcutSelection {
            calls.increment()
            return .init(image: image.attachment, label: "截图")
        }
        viewModel.beginVoice(captureSelection: false)
        try await waitUntil { self.fakeVoice.startCount == 1 && !self.viewModel.checkingSelection }
        XCTAssertEqual(viewModel.context?.image, image.attachment)
        viewModel.endVoiceAndSend()
        try await waitUntil { sent.value == 1 && !self.viewModel.isStreaming }
        XCTAssertEqual(viewModel.messages.first(where: { $0.role == .user })?.parts, [.image(image.attachment), .text("这张图是什么")])
        XCTAssertEqual(calls.value, 2)
        XCTAssertNil(viewModel.context)
    }

    func testPointOnlyImageKeepsVoiceDraftForReviewEvenIfTheFrameWasStable() async throws {
        let image = try ActionReference(data: makeTiff()).attachment
        let rect = CGRect(x: 62, y: 54, width: 110, height: 120)
        let candidate = SelectionProvider.Capture(image: image, label: "点选图片",
                                                  needsImageReview: true, screenRect: rect)
        XCTAssertNil(SelectionProvider.Capture(image: image, label: "截图", screenRect: rect).questionHint)
        viewModel.voiceAutoSendCheck = { true }
        fakeVoice.scriptedTranscript = "读一下内容"
        viewModel.chatStreamProvider = { _, _ in
            XCTFail("轮播图可能已更换，不应自动发送")
            return AsyncThrowingStream { $0.finish() }
        }
        viewModel.startShortcutSelection { candidate }
        viewModel.beginVoice(captureSelection: false)
        try await waitUntil { self.fakeVoice.isRecording && !self.viewModel.checkingSelection }
        XCTAssertNotNil(viewModel.selectionHint)
        viewModel.endVoiceAndSend()
        try await waitUntil { !self.viewModel.isTranscribing }
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertEqual(viewModel.input, "读一下内容")
        XCTAssertEqual(viewModel.context?.image, image)
        viewModel.removeContextImage()
        XCTAssertNil(viewModel.selectionHint)
        XCTAssertEqual(viewModel.input, "读一下内容")
    }

    func testRetargetOnlyHoverAndPreservePendingVoiceDraft() async throws {
        let image = try ActionReference(data: makeTiff()).attachment
        let rect = CGRect(x: 12, y: 14, width: 80, height: 90)
        XCTAssertTrue(viewModel.canRetargetQuestion)
        for explicit in [
            SelectionProvider.Capture(text: "选中文字"),
            .init(image: image, label: "截图", screenRect: rect),
            .init(image: image, label: "复制的图片", needsImageReview: true),
            .init(text: "原文", image: image, needsImageReview: true, screenRect: rect)
        ] {
            viewModel.context = explicit
            XCTAssertFalse(viewModel.canRetargetQuestion)
        }
        viewModel.context = nil
        viewModel.voiceAutoSendCheck = { false }
        viewModel.stageVoiceResult(spoken: "解释一下", captured: .init(image: image, needsImageReview: true, screenRect: rect),
                                   reachedLimit: false)
        XCTAssertTrue(viewModel.canRetargetQuestion)
        viewModel.startShortcutSelection(keepingDraft: true) { .init(failure: .unreadableImage) }
        await viewModel.finishShortcutTap()
        XCTAssertEqual(viewModel.input, "解释一下")
        XCTAssertNil(viewModel.context)
        XCTAssertNotNil(viewModel.selectionHint)
        XCTAssertTrue(viewModel.messages.isEmpty)
    }

    func testQuestionKeyOnOpenPanelAdoptsCopyOnceAndRespectsDeletion() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let selections = PointedSelection(copies: RecentImageCopy(board: board))
        let spy = MonitorSpy()
        let controller = ChatPanelController(viewModel: viewModel,
            voiceEscapeMonitor: makeRetainedMonitor(install: spy.install, remove: spy.remove), selections: selections)
        Self.retainedControllers.append(controller)
        viewModel.pasteboard = board
        viewModel.input = "保留这个问题"
        board.clearContents()
        board.setData(makeTiff(), forType: .tiff)
        controller.chatKeyDown()
        XCTAssertEqual(viewModel.context?.label, "复制的图片")
        XCTAssertNotNil(viewModel.context?.image)
        XCTAssertEqual(viewModel.input, "保留这个问题")
        viewModel.removeContextImage()
        controller.hideWindow()
        controller.chatKeyDown()
        XCTAssertNil(viewModel.context)
        controller.hideWindow()
        XCTAssertEqual(viewModel.input, "保留这个问题")
        XCTAssertTrue(viewModel.messages.isEmpty)
    }

    func testFreshImageVoiceReleaseSendsJustTheDisplayedBitmapOnce() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        viewModel.pasteboard = board
        let recent = RecentImageCopy(board: board)
        board.clearContents()
        board.setData(makeTiff(), forType: .tiff)
        let sent = Counter()
        viewModel.chatStreamProvider = { _, _ in
            sent.increment()
            return AsyncThrowingStream { $0.yield("已收到"); $0.finish() }
        }
        fakeVoice.scriptedTranscript = "这里写的是什么"
        viewModel.voiceAutoSendCheck = { true }
        viewModel.startShortcutSelection { recent.take() ?? .init(failure: .invalidCopy) }
        viewModel.beginVoice(captureSelection: false)
        try await waitUntil { self.fakeVoice.isRecording && !self.viewModel.checkingSelection }
        let image = try XCTUnwrap(viewModel.context?.image)
        XCTAssertNil(viewModel.context?.screenRect)
        XCTAssertEqual(viewModel.context?.label, "复制的图片")
        XCTAssertEqual(sent.value, 0)
        viewModel.endVoiceAndSend()
        try await waitUntil { sent.value == 1 && !self.viewModel.isStreaming }
        XCTAssertEqual(viewModel.messages.first(where: { $0.role == .user })?.parts, [.image(image), .text("这里写的是什么")])
        XCTAssertNil(recent.take())
        XCTAssertNil(viewModel.context)
    }

    func testViewerBitmapArrivingAfterVoiceReleaseKeepsDraftWithoutResending() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        viewModel.pasteboard = board
        let copies = RecentImageCopy(board: board)
        let bytes = makeTiff()
        let snapshot = ClipboardSnapshot(board)
        board.clearContents()
        board.setData(Data([1]), forType: .init("test.viewer.format"))
        let first = board.changeCount
        viewModel.voiceAutoSendCheck = { true }
        fakeVoice.scriptedTranscript = "帮我看看"
        viewModel.chatStreamProvider = { _, _ in
            XCTFail("看图器延迟发布的图片需要核对")
            return AsyncThrowingStream { $0.finish() }
        }
        viewModel.startShortcutSelection {
            await SelectionProvider.finishActionCopy(using: copies, snapshot: snapshot, firstVersion: first,
                deadline: Date().addingTimeInterval(0.42), valid: { true })
        }
        viewModel.beginVoice(captureSelection: false)
        try await waitUntil { self.fakeVoice.isRecording }
        viewModel.endVoiceAndSend()
        board.clearContents()
        board.setData(bytes, forType: .tiff)
        try await waitUntil { !self.viewModel.isTranscribing && !self.viewModel.checkingSelection }
        XCTAssertEqual(viewModel.context?.image, try XCTUnwrap(ImageEncoder.encode(data: bytes)))
        XCTAssertEqual(viewModel.input, "帮我看看")
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertTrue(viewModel.selectionHint?.contains("核对") == true)
        XCTAssertNil(copies.take())
    }

    func testTapThenVoiceInsidePanelRequiresReviewIfClipboardChanged() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        viewModel.pasteboard = board
        let recent = RecentImageCopy(board: board)
        board.clearContents()
        board.setData(makeTiff(), forType: .tiff)
        viewModel.chatStreamProvider = { _, _ in
            XCTFail("提问面板中继续说话也要核对原图")
            return AsyncThrowingStream { $0.finish() }
        }
        viewModel.voiceAutoSendCheck = { true }
        viewModel.startShortcutSelection { recent.take() ?? .init(failure: .invalidCopy) }
        await viewModel.finishShortcutTap()
        let preview = try XCTUnwrap(viewModel.context?.image)
        fakeVoice.scriptedTranscript = "翻译"
        viewModel.beginVoice(captureSelection: false)
        try await waitUntil { self.fakeVoice.isRecording }
        board.clearContents()
        viewModel.endVoiceAndSend()
        try await waitUntil { !self.viewModel.isTranscribing }
        XCTAssertEqual(viewModel.context?.image, preview)
        XCTAssertNotNil(viewModel.selectionHint)
        XCTAssertTrue(viewModel.messages.isEmpty)
    }

    func testClipboardChangesWhileTalkingRequireReviewAndRemovalSurvivesCancel() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        viewModel.pasteboard = board
        let recent = RecentImageCopy(board: board)
        board.clearContents()
        board.setData(makeTiff(), forType: .tiff)
        viewModel.chatStreamProvider = { _, _ in
            XCTFail("剪贴板变动后不允许自动发送")
            return AsyncThrowingStream { $0.finish() }
        }
        viewModel.voiceAutoSendCheck = { true }
        fakeVoice.scriptedTranscript = "提取标题"
        viewModel.startShortcutSelection { recent.take() ?? .init(failure: .invalidCopy) }
        viewModel.beginVoice(captureSelection: false)
        try await waitUntil { self.fakeVoice.isRecording && !self.viewModel.checkingSelection }
        let preview = try XCTUnwrap(viewModel.context?.image)
        board.clearContents()
        board.setString("第二次复制", forType: .string)
        viewModel.endVoiceAndSend()
        try await waitUntil { !self.viewModel.isTranscribing }
        XCTAssertEqual(viewModel.input, "提取标题")
        XCTAssertEqual(viewModel.context?.image, preview)
        XCTAssertTrue(viewModel.selectionHint?.contains("剪贴板") == true)
        XCTAssertTrue(viewModel.messages.isEmpty)
        viewModel.removeContextImage()
        viewModel.cancelVoiceSession()
        XCTAssertNil(viewModel.context)
    }

    func testAnnotatedAreaGoesDirectlyToVoiceAndCancelDoesNotRestoreIt() async throws {
        let display = try XCTUnwrap(NSScreen.main)
        let bitmap = try ActionImage.sample(.readText)
        let size = CGSize(width: 1800, height: 900)
        let screen = ScreenshotScreen(screen: display, cgImage: bitmap, image: NSImage(cgImage: bitmap, size: size),
                                      pixelatedImage: nil, pointSize: size, scale: 2)
        let bounds = CGRect(x: 24, y: 25, width: 1600, height: 800)
        let area = bounds.offsetBy(dx: -1800, dy: 0)
        let mark = ScreenshotAnnotation.rectangle(rect: CGRect(x: 200, y: 200, width: 400, height: 400),
                                                  ink: .red, lineWidth: 10)
        let shot = try XCTUnwrap(ScreenshotAnnotationRenderer.renderQuestion(
            screen: screen, selection: bounds, annotations: [mark], screenRect: area))
        let image = try XCTUnwrap(shot.image)
        XCTAssertEqual(image.width, 1024)
        XCTAssertEqual(image.height, 512)
        XCTAssertNotEqual(image, ScreenshotAnnotationRenderer.renderQuestion(
            screen: screen, selection: bounds, annotations: [], screenRect: area)?.image)
        XCTAssertNil(shot.copyVersion)
        fakeVoice.scriptedTranscript = "红框里写了什么"
        viewModel.voiceAutoSendCheck = { false }
        viewModel.startShortcutSelection { shot }
        viewModel.beginVoice(captureSelection: false)
        try await waitUntil { self.fakeVoice.isRecording && !self.viewModel.checkingSelection }
        XCTAssertEqual(viewModel.context?.screenRect, area)
        viewModel.endVoiceAndSend()
        try await waitUntil { !self.viewModel.isTranscribing }
        XCTAssertEqual(viewModel.input, "红框里写了什么")
        XCTAssertEqual(viewModel.context?.image, image)
        XCTAssertEqual(viewModel.context?.label, "截图")
        XCTAssertTrue(viewModel.messages.isEmpty)
        viewModel.cancelVoiceSession()
        XCTAssertNil(viewModel.context)
    }

    func testMissedImageKeepsVoiceDraftWithoutAnUnrelatedRequest() async throws {
        viewModel.voiceAutoSendCheck = { true }
        viewModel.chatStreamProvider = { _, _ in
            XCTFail("未取到图片，不应发送")
            return AsyncThrowingStream { $0.finish() }
        }
        fakeVoice.scriptedTranscript = "帮我分析这张图"
        viewModel.context = .init(text: "上一轮的材料")
        viewModel.startShortcutSelection { .init(failure: .timeout) }
        viewModel.beginVoice(captureSelection: false)
        try await waitUntil { self.fakeVoice.startCount == 1 }
        viewModel.endVoiceAndSend()
        try await waitUntil { !self.viewModel.isTranscribing }
        XCTAssertEqual(viewModel.input, "帮我分析这张图")
        XCTAssertTrue(viewModel.selectionHint?.contains("框选") == true)
        XCTAssertNil(viewModel.context)
        XCTAssertTrue(viewModel.messages.isEmpty)
        let image = try XCTUnwrap(ImageEncoder.encode(data: makeTiff()))
        viewModel.attachScreenshot(image)
        XCTAssertEqual(viewModel.input, "帮我分析这张图")
        XCTAssertNil(viewModel.selectionHint)
        XCTAssertEqual(viewModel.context?.image, image)
    }

    func testLateImageOrUnverifiedWindowNeverAutoSends() async throws {
        viewModel.voiceAutoSendCheck = { true }
        fakeVoice.scriptedTranscript = "看看这里"
        let image = try XCTUnwrap(ImageEncoder.encode(data: makeTiff()))
        viewModel.startShortcutSelection {
            try? await Task.sleep(for: .milliseconds(180))
            return .init(image: image, label: "点选图片")
        }
        viewModel.beginVoice(captureSelection: false)
        try await waitUntil { self.fakeVoice.startCount == 1 }
        viewModel.endVoiceAndSend()
        try await waitUntil { !self.viewModel.isTranscribing }
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertEqual(viewModel.context?.image, image)
        XCTAssertTrue(viewModel.selectionHint?.contains("核对") == true)
        viewModel.startShortcutSelection { .init(text: "不应出现", failure: .focusChanged) }
        await viewModel.finishShortcutTap()
        XCTAssertNil(viewModel.context)
        XCTAssertNotNil(viewModel.selectionHint)
    }

    func testSupersededAndCancelledLookupsCannotRestorePreviousContext() async throws {
        viewModel.startShortcutSelection {
            try? await Task.sleep(for: .milliseconds(40))
            return .init(text: "旧选区")
        }
        await Task.yield()
        viewModel.startShortcutSelection { .init(text: "当前选区") }
        await viewModel.finishShortcutTap()
        try await Task.sleep(for: .milliseconds(70))
        XCTAssertEqual(viewModel.context?.text, "当前选区")
        viewModel.resetShortcutSelection()
        XCTAssertNil(viewModel.context)
        XCTAssertFalse(viewModel.didCheckSelection)
        viewModel.startShortcutSelection { .init(failure: .screenPermission) }
        await viewModel.finishShortcutTap()
        XCTAssertTrue(viewModel.selectionHint?.contains("屏幕录制") == true)
        viewModel.resetShortcutSelection()
        XCTAssertNil(viewModel.selectionHint)
    }

    func testLastClickBelongsToOneAppAndExpires() async {
        let selection = PointedSelection()
        let click = PointedSelection.Click(pid: 1, windowID: 3, point: CGPoint(x: 214, y: 156), right: true, time: 20)
        selection.record(click)
        XCTAssertEqual(selection.click(for: 1, now: 22), click)
        XCTAssertNil(selection.click(for: 2, now: 22))
        XCTAssertNil(selection.click(for: 1, now: 19))
        XCTAssertNil(selection.click(for: 1, now: 33))
        selection.clear()
        XCTAssertNil(selection.click(for: 1, now: 21))
    }

    func testPointedImageClipsToWindowViewportAndActualClick() {
        let frame = CGRect(x: -700, y: 50, width: 540, height: 490)
        let window = CGRect(x: -660, y: 40, width: 620, height: 640)
        let area = CGRect(x: -660, y: 134, width: 620, height: 312)
        let p = CGPoint(x: -430, y: 234)
        XCTAssertEqual(ImageHit.bounded(frame, at: p, in: window, viewport: area),
                       CGRect(x: -660, y: 134, width: 500, height: 312))
        XCTAssertNil(ImageHit.bounded(frame, at: .zero, in: window, viewport: nil))
        XCTAssertNil(ImageHit.bounded(frame, at: .init(x: -430, y: 120), in: window, viewport: area))
        let icon = CGRect(x: -440, y: 220, width: 32, height: 32)
        XCTAssertEqual(ImageHit.bounded(icon, at: p, in: window, viewport: nil), icon)
        XCTAssertNil(ImageHit.bounded(frame, at: p, in: window, viewport: .zero))
    }

    func testScreenshotOverridesClickOnlyWhileFreshAndUnchanged() async throws {
        let selection = PointedSelection()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); selection.clear() }
        let data = makeTiff()
        board.setData(data, forType: .tiff)
        ClipboardImageProvenance.noteWrite(to: board, label: "截图")
        let ticket = try XCTUnwrap(ClipboardImageProvenance.ticket(on: board))
        selection.record(.init(pid: 1, windowID: 2, point: .zero, right: false, time: 10))
        selection.recordScreenshot(ticket: ticket, on: board, now: 12)
        XCTAssertNil(selection.click(for: 1, now: 13))
        XCTAssertEqual(selection.consumeScreenshot(on: board, now: 14)?.label, "截图")
        XCTAssertNil(selection.consumeScreenshot(on: board, now: 15))
        selection.recordScreenshot(ticket: ticket, on: board, now: 12)
        board.clearContents()
        board.setData(data, forType: .tiff)
        XCTAssertNil(selection.consumeScreenshot(on: board, now: 13))
        selection.recordScreenshot(data: data, on: board, now: 12)
        XCTAssertNil(selection.consumeScreenshot(on: board, now: 43))
        selection.recordScreenshot(data: data, on: board, now: 12)
        XCTAssertEqual(selection.consumeScreenshot(on: board, now: 13)?.actionReference?.data, data)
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
