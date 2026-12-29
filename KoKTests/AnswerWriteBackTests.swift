//
//  AnswerWriteBackTests.swift
//  KoKTests
//
//  问答回答写回原处（阶段一 T2–T6）的规则：
//  - 只有「这一轮确实抓过一次、而且那次没有选区」的回答才有落点
//  - 有落点时 ⌘↩ 把回答插回来源 App 的光标处；失败一律「复制 + 一句能照做的提示」
//  - 面板上最后一条是回答但它不能写回时，⌘↩ 给提示，不去替换更早那张翻译卡
//  - 「继续问」把原文和译文一起带进上下文
//
//  测试不联网（注入流来源），不激活别的 App、不发 ⌘V（注入 writeBackProvider），
//  不碰用户数据（临时目录 + 命名剪贴板）。
//

import XCTest
import AppKit

@MainActor
final class AnswerWriteBackTests: XCTestCase {

    /// 记录写回调用：只记文字与目标进程，不真的粘贴
    nonisolated final class WriteBackSpy: @unchecked Sendable {
        private(set) var calls: [(text: String, pid: pid_t)] = []
        var outcome: WriteBack.Outcome = .written

        func record(_ text: String, _ target: NSRunningApplication?) {
            calls.append((text, target?.processIdentifier ?? -1))
        }
    }

    private var tempDirectory: URL!
    private var viewModel: ChatViewModel!
    private var pasteboard: NSPasteboard!
    private var spy: WriteBackSpy!
    /// 充当「用户所在的 App」的进程
    private var sourceApp: NSRunningApplication!

    override func setUp() async throws {
        try await super.setUp()
        UserDefaults.standard.set(false, forKey: "voice_chat_auto_send")

        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-tests-answer-\(UUID().uuidString)", isDirectory: true)
        viewModel = ChatViewModel(
            resultStore: ResultStore(directory: tempDirectory),
            conversationStore: ConversationStore(
                directory: tempDirectory.appendingPathComponent("conversation", isDirectory: true)
            )
        )
        pasteboard = NSPasteboard(name: NSPasteboard.Name("KoKTests-answer-\(UUID().uuidString)"))
        viewModel.pasteboard = pasteboard
        sourceApp = try Self.anyRunningApplication()

        spy = WriteBackSpy()
        let spy = self.spy!
        viewModel.writeBackProvider = { text, target, mode, _ in
            XCTAssertEqual(mode, .insertAtCaret)
            spy.record(text, target.app)
            return spy.outcome
        }
        // 测试进程不是 KoK，但它也不该被当成「用户的目标 App」；这里显式放行
        viewModel.isWritableTarget = { _ in true }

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
        EngineManager.shared.providers = []
        EngineManager.shared.selectedEngineId = nil
        EngineManager.shared.chatEngineId = nil
        try? FileManager.default.removeItem(at: tempDirectory)
        try await super.tearDown()
    }

    // MARK: - 没有选区：回答可以插回光标

    private var verifiedCaret: SelectionProvider.Capture {
        SelectionProvider.Capture(sourceApp: sourceApp, writeBackTarget: .preview(source: "", app: sourceApp))
    }

    func testUnknownEditorCannotReceiveAnAnswer() async throws {
        await stageAndAnswer(spoken: "一句话", captured: SelectionProvider.Capture(sourceApp: sourceApp))
        XCTAssertFalse(try XCTUnwrap(lastAnswer).canApplyReply)
        viewModel.applyLatestResult()
        XCTAssertTrue(spy.calls.isEmpty)
    }

    func testAnswerWithoutSelectionCanBeWrittenBack() async throws {
        await stageAndAnswer(spoken: "帮我回一封感谢信", captured: verifiedCaret)

        let answer = try XCTUnwrap(lastAnswer)
        XCTAssertNotNil(answer.replyTarget)
        XCTAssertTrue(answer.canApplyReply, "没有选区时回答应该有落点")

        viewModel.applyLatestResult()
        try await waitUntil { self.spy.calls.count == 1 }

        XCTAssertEqual(spy.calls.first?.text, "好的，我来写")
        XCTAssertEqual(spy.calls.first?.pid, sourceApp.processIdentifier)
    }

    func testFailedAnswerPreservesClipboardChangedWhileCheckingTarget() async throws {
        await stageAndAnswer(spoken: "帮我回一封感谢信", captured: verifiedCaret)
        viewModel.writeBackProvider = { _, _, _, board in
            board.clearContents()
            board.setString("刚复制的新内容", forType: .string)
            return .notActivated
        }
        viewModel.applyLatestResult()
        try await waitUntil { self.viewModel.errorMessage != nil }
        XCTAssertEqual(pasteboard.string(forType: .string), "刚复制的新内容")
        XCTAssertEqual(lastAnswer?.content, "好的，我来写")
        XCTAssertTrue(viewModel.errorMessage?.contains("未覆盖") == true)
    }

    func testWriteBackFailureCopiesAnswerAndExplainsWhy() async throws {
        spy.outcome = .notActivated
        await stageAndAnswer(spoken: "帮我回一封感谢信", captured: verifiedCaret)

        viewModel.applyLatestResult()
        try await waitUntil { self.spy.calls.count == 1 }
        try await waitUntil { self.pasteboard.string(forType: .string) == "好的，我来写" }

        XCTAssertEqual(pasteboard.string(forType: .string), "好的，我来写", "写回失败时文字必须留在剪贴板")
        XCTAssertTrue(viewModel.errorMessage?.contains("无法确认插入位置") == true)
    }

    func testIncompleteAnswerCannotBeWrittenBack() async throws {
        viewModel.chatStreamProvider = { _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("好的")
                continuation.finish(throwing: URLError(.networkConnectionLost))
            }
        }
        viewModel.stageVoiceResult(
            spoken: "帮我回一封感谢信",
            captured: verifiedCaret,
            reachedLimit: false
        )
        viewModel.send()
        try await waitUntil { !self.viewModel.isStreaming }

        let answer = try XCTUnwrap(lastAnswer)
        XCTAssertTrue(answer.incomplete, "流式中断的回答必须标成不完整")
        XCTAssertFalse(answer.canApplyReply, "半截回答不能写回原处")

        viewModel.applyLatestResult()
        XCTAssertTrue(spy.calls.isEmpty)
    }

    // MARK: - 有选区：回答不给写回

    func testAnswerWithSelectionIsNotWrittenBack() async throws {
        await stageAndAnswer(
            spoken: "这段什么意思",
            captured: SelectionProvider.Capture(text: "func hello() {}", sourceApp: sourceApp)
        )

        let answer = try XCTUnwrap(lastAnswer)
        XCTAssertNil(answer.replyTarget, "有选区时写回会覆盖用户选中的内容，不能给")
        XCTAssertFalse(answer.canApplyReply)

        viewModel.applyLatestResult()
        XCTAssertTrue(spy.calls.isEmpty, "不能偷偷写回")
        XCTAssertNotNil(viewModel.notice, "按了要有提示")
    }

    func testAnswerCannotBeWrittenBackAfterPanelReopenedWithoutCapture() async throws {
        // 第一轮：抓过，确实没有选区
        await stageAndAnswer(spoken: "第一轮", captured: verifiedCaret)
        XCTAssertTrue(try XCTUnwrap(lastAnswer).canApplyReply)

        // 面板被重新打开（⌘3 点按）：这一轮不抓取，上一轮的结论不能带过来
        viewModel.noteRoundWithoutCapture()
        viewModel.chatStreamProvider = { _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("第二轮的回答")
                continuation.finish()
            }
        }
        viewModel.input = "第二轮"
        viewModel.send()
        try await waitUntil { !self.viewModel.isStreaming && self.lastAnswer?.content == "第二轮的回答" }

        let answer = try XCTUnwrap(lastAnswer)
        XCTAssertNil(answer.replyTarget, "没抓过就不知道来源 App 里有没有选区")
        XCTAssertFalse(answer.canApplyReply)
    }

    // MARK: - ⌘↩ 的分发

    func testLatestResultPrefersAnswerOverOlderTranslationCard() async throws {
        viewModel.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("你好，世界")
                continuation.finish()
            }
        }
        viewModel.runTransform(text: "hello world", action: .translate)
        try await waitUntil { !self.viewModel.isStreaming }

        await stageAndAnswer(spoken: "帮我回一封感谢信", captured: verifiedCaret)

        viewModel.applyLatestResult()
        try await waitUntil { self.spy.calls.count == 1 }

        XCTAssertEqual(spy.calls.first?.text, "好的，我来写", "⌘↩ 送回的是面板上最近的结果")
    }

    func testDoesNotReplaceOlderCardWhenLatestAnswerCannotBeWrittenBack() async throws {
        viewModel.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("你好，世界")
                continuation.finish()
            }
        }
        viewModel.runTransform(text: "hello world", action: .translate)
        try await waitUntil { !self.viewModel.isStreaming }

        await stageAndAnswer(
            spoken: "这段什么意思",
            captured: SelectionProvider.Capture(text: "hello world", sourceApp: sourceApp)
        )

        let before = pasteboard.changeCount
        viewModel.applyLatestResult()

        XCTAssertTrue(spy.calls.isEmpty, "不能退回去替换更早那张翻译卡")
        XCTAssertEqual(pasteboard.changeCount, before, "剪贴板不能被动到")
        XCTAssertNotNil(viewModel.notice)
    }

    func testApplyLatestResultExplainsWhenThereIsNothingToWriteBack() {
        viewModel.applyLatestResult()

        XCTAssertTrue(spy.calls.isEmpty)
        XCTAssertNotNil(viewModel.notice, "⌘↩ 不能悄悄消失")
    }

    func testFailedCardStillRefusesToReplaceAndSaysSo() async throws {
        viewModel.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.finish(throwing: URLError(.notConnectedToInternet))
            }
        }
        viewModel.runTransform(text: "hello", action: .translate)
        try await waitUntil { !self.viewModel.isStreaming }

        let before = pasteboard.changeCount
        viewModel.applyLatestResult()

        XCTAssertTrue(spy.calls.isEmpty)
        XCTAssertEqual(pasteboard.changeCount, before, "失败卡片不能碰剪贴板")
        XCTAssertNotNil(viewModel.notice)
    }

    // MARK: - 继续问

    func testHistoricalRetranslationCannotBorrowNewSelection() async throws {
        viewModel.transformStreamProvider = { _, _, source in
            AsyncThrowingStream { $0.yield("译文：" + source); $0.finish() }
        }
        viewModel.runTransform(text: "A", action: .translate, origin: .preview(source: "A", app: sourceApp))
        try await waitUntil { !self.viewModel.isStreaming }
        let first = try XCTUnwrap(viewModel.displayedMessages.last)
        XCTAssertTrue(first.canReplaceSource)
        viewModel.runTransform(text: "B", action: .translate, origin: .preview(source: "B", app: sourceApp, location: 10))
        try await waitUntil { !self.viewModel.isStreaming }
        XCTAssertTrue(try XCTUnwrap(viewModel.displayedMessages.last).canReplaceSource)
        XCTAssertNil(viewModel.messages.first { $0.id == first.id }?.replacementTarget)
        viewModel.retranslate(cardId: first.id)
        try await waitUntil { !self.viewModel.isStreaming }
        let retried = try XCTUnwrap(viewModel.displayedMessages.last)
        XCTAssertFalse(retried.canReplaceSource)
        viewModel.applyLatestResult()
        XCTAssertEqual(pasteboard.string(forType: .string), "译文：A")
        XCTAssertTrue(spy.calls.isEmpty)
    }

    func testOverlappingCapturesOnlyTranslateNewestSelection() async throws {
        var releaseFirst: CheckedContinuation<SelectionProvider.Capture, Never>?
        var attempts = 0
        var translated = [String]()
        viewModel.captureTranslation = {
            attempts += 1
            if attempts == 1 { return await withCheckedContinuation { releaseFirst = $0 } }
            return SelectionProvider.Capture(text: "new")
        }
        viewModel.transformStreamProvider = { _, _, source in
            translated.append(source)
            return AsyncThrowingStream { $0.yield("译文"); $0.finish() }
        }
        viewModel.beginTransform()
        try await waitUntil { releaseFirst != nil }
        viewModel.beginTransform()
        try await waitUntil { !self.viewModel.isStreaming && !translated.isEmpty }
        releaseFirst?.resume(returning: SelectionProvider.Capture(text: "old"))
        await Task.yield()
        XCTAssertEqual(translated, ["new"])
        XCTAssertEqual(viewModel.displayedMessages.last?.transformSource, "new")
    }

    func testWhitespaceResultCannotBecomeReplacement() async throws {
        viewModel.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { $0.yield(" \n\t"); $0.finish() }
        }
        viewModel.runTransform(text: "hello", action: .translate, origin: .preview(source: "hello", app: sourceApp))
        try await waitUntil { !self.viewModel.isStreaming }
        let card = try XCTUnwrap(viewModel.displayedMessages.last)
        XCTAssertEqual(card.transformState, .failed)
        XCTAssertFalse(card.canReplaceSource)
        XCTAssertFalse(card.canCopyContent)
        XCTAssertEqual(viewModel.errorAction, .retry)
        XCTAssertTrue(viewModel.history.isEmpty)
    }

    func testStopBeforeWriteBackStartsNeverPastes() async throws {
        await stageAndAnswer(spoken: "你好", captured: verifiedCaret)
        XCTAssertTrue(try XCTUnwrap(lastAnswer).canApplyReply)
        viewModel.applyLatestResult()
        viewModel.stop()
        await Task.yield()
        XCTAssertTrue(spy.calls.isEmpty)
        XCTAssertNil(lastAnswer?.replyTarget)
    }

    func testCancelledVoiceDraftCannotLendItsOriginToNextQuestion() async throws {
        viewModel.stageVoiceResult(spoken: "取消", captured: verifiedCaret, reachedLimit: false)
        viewModel.cancelVoiceSession()
        viewModel.chatStreamProvider = { _, _ in
            AsyncThrowingStream { $0.yield("收到"); $0.finish() }
        }
        viewModel.input = "另一个问题"
        XCTAssertTrue(viewModel.send())
        try await waitUntil { !self.viewModel.isStreaming }
        XCTAssertNil(lastAnswer?.replyTarget)
    }

    func testContinueAskCarriesSourceAndTranslation() async throws {
        viewModel.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("你好，世界")
                continuation.finish()
            }
        }
        viewModel.runTransform(text: "hello world", action: .translate)
        try await waitUntil { !self.viewModel.isStreaming }

        viewModel.askAboutCurrentCard()

        let context = try XCTUnwrap(viewModel.context)
        XCTAssertTrue(context.text?.contains("hello world") == true, "原文要带上")
        XCTAssertTrue(context.text?.contains("你好，世界") == true, "译文要带上")
        XCTAssertEqual(viewModel.activeAction, .chat, "切回提问形态")
    }

    func testContinueAskRefusesIncompleteCard() async throws {
        viewModel.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("你好")
                continuation.finish(throwing: URLError(.networkConnectionLost))
            }
        }
        viewModel.runTransform(text: "hello world", action: .translate)
        try await waitUntil { !self.viewModel.isStreaming }

        viewModel.askAboutCurrentCard()

        XCTAssertNil(viewModel.context, "没完成的卡片不能当上下文")
        XCTAssertNotNil(viewModel.notice)
    }

    // MARK: - 辅助

    /// 任意一个真实在跑的 App，只当「用户所在的 App」这个令牌用：
    /// 写回本身是注入的假实现，不会真的去激活它、也不会往里面粘贴。
    /// xctest 进程自己拿不到 NSRunningApplication，只能借一个真的。
    private static func anyRunningApplication() throws -> NSRunningApplication {
        guard let app = NSWorkspace.shared.frontmostApplication
            ?? NSWorkspace.shared.runningApplications.first(where: { !$0.isTerminated }) else {
            throw XCTSkip("这台机器上没有可用的 App，无法构造写回目标")
        }
        return app
    }

    private var lastAnswer: ChatMessage? {
        viewModel.messages.last { $0.role == .assistant && $0.transformSource == nil }
    }

    /// 走一遍「语音识别完成 → 用户确认发送 → 回答流式完成」
    private func stageAndAnswer(spoken: String, captured: SelectionProvider.Capture?) async {
        viewModel.chatStreamProvider = { _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("好的，我来写")
                continuation.finish()
            }
        }
        viewModel.stageVoiceResult(spoken: spoken, captured: captured, reachedLimit: false)
        viewModel.send()
        try? await waitUntil {
            !self.viewModel.isStreaming && self.lastAnswer?.content == "好的，我来写"
        }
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
