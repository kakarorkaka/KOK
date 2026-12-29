//
//  TranslationFlowTests.swift
//  KoKTests
//
//  第 3 轮：划词翻译链路的手感。
//  - #9  连续翻译只留当前这一张卡片，旧译文仍进结果历史
//  - #28 历史条目点开先看详情，不触发任何模型调用；「重新生成」是显式按钮
//  - #29 切换方向有明确反馈；当前方向真的决定目标语言
//  - 手动停止后，之前失败留下的重试记录不会让 retry() 重跑更早的原文
//
//  测试不联网（注入流来源），不碰用户数据（临时目录）。
//

import XCTest
import AppKit
import Combine

@MainActor
final class TranslationFlowTests: XCTestCase {

    /// 闭包按值捕获局部变量，用引用类型才看得见改动。
    /// 标 nonisolated：默认 MainActor 隔离的类在同步测试方法结束时释放会撞上隔离析构。
    nonisolated final class Counter {
        private(set) var value = 0
        func increment() { value += 1 }
    }

    private var tempDirectory: URL!
    private var store: ResultStore!
    private var viewModel: ChatViewModel!

    override func setUp() async throws {
        try await super.setUp()

        // 方向会持久化到 UserDefaults：测试前后都清掉，避免用例之间互相影响
        UserDefaults.standard.removeObject(forKey: "translation_direction")

        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-flow-\(UUID().uuidString)", isDirectory: true)
        store = ResultStore(directory: tempDirectory)
        viewModel = ChatViewModel(
            resultStore: store,
            conversationStore: ConversationStore(directory: tempDirectory.appendingPathComponent("conversation", isDirectory: true))
        )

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
        UserDefaults.standard.removeObject(forKey: "translation_direction")
        EngineManager.shared.providers = []
        EngineManager.shared.selectedEngineId = nil
        EngineManager.shared.chatEngineId = nil
        try? FileManager.default.removeItem(at: tempDirectory)
        try await super.tearDown()
    }

    func testManualRecoveryOnlySendsExplicitTextAndCannotWriteBack() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("粘贴内容", forType: .string)
        viewModel.pasteboard = board
        viewModel.input = "保留草稿"
        viewModel.activeAction = .translate
        viewModel.accessibilityTrustCheck = { true }
        viewModel.captureTranslation = { .init(failure: .timeout) }
        var sent: [String] = []
        viewModel.transformStreamProvider = { action, _, text in
            XCTAssertEqual(action, .translate)
            sent.append(text)
            return AsyncThrowingStream { $0.yield("译文"); $0.finish() }
        }
        viewModel.beginTransform()
        try await waitUntil { self.viewModel.captureHint != nil }
        XCTAssertTrue(sent.isEmpty)
        viewModel.pasteForTranslation()
        try await waitUntil { !self.viewModel.isStreaming }
        XCTAssertEqual(sent, ["粘贴内容"])
        XCTAssertNil(viewModel.captureHint)
        XCTAssertFalse(try XCTUnwrap(viewModel.messages.last).canReplaceSource)
        viewModel.handleCaptureFailure(accessibilityTrusted: true)
        viewModel.translateManualText("键入内容")
        try await waitUntil { !self.viewModel.isStreaming }
        XCTAssertEqual(sent, ["粘贴内容", "键入内容"])
        XCTAssertEqual(viewModel.input, "保留草稿")
        XCTAssertFalse(try XCTUnwrap(viewModel.messages.last).canReplaceSource)
    }

    // MARK: - #9 卡片不堆积

    func testSettingsDirectionChangeDoesNotResendSelection() async throws {
        let calls = Counter()
        viewModel.transformStreamProvider = { _, _, _ in
            calls.increment()
            return AsyncThrowingStream { $0.yield("示例"); $0.finish() }
        }
        XCTAssertTrue(viewModel.runTransform(text: "sample", action: .translate))
        try await waitUntil { !self.viewModel.isStreaming }
        let card = viewModel.currentTransformCardId
        let direction = try XCTUnwrap(TranslateDirection.allCases.first { $0 != .auto })
        viewModel.setPreferredDirection(direction)
        await Task.yield()
        XCTAssertEqual(viewModel.direction, direction)
        XCTAssertEqual(viewModel.currentTransformCardId, card)
        XCTAssertEqual(calls.value, 1)
    }

    func testCancelledBeforeSchedulingNeverCallsProvider() async throws {
        let calls = Counter()
        viewModel.transformStreamProvider = { _, _, _ in
            calls.increment()
            return AsyncThrowingStream { $0.yield("完成"); $0.finish() }
        }
        for _ in 0..<30 {
            XCTAssertTrue(viewModel.runTransform(text: "cancelled", action: .translate))
            viewModel.stop()
        }
        XCTAssertTrue(viewModel.runTransform(text: "latest", action: .translate))
        try await waitUntil { !self.viewModel.isStreaming }
        XCTAssertEqual(calls.value, 1)
        XCTAssertEqual(viewModel.history.map(\.outputText), ["完成"])
    }

    func testBurstReplacesInFlightRequestsAndIgnoresLateResults() async throws {
        var channels: [AsyncThrowingStream<String, Error>.Continuation] = []
        viewModel.transformStreamProvider = { _, _, _ in
            let pair = AsyncThrowingStream<String, Error>.makeStream()
            channels.append(pair.continuation)
            return pair.stream
        }
        for i in 0..<30 {
            XCTAssertTrue(viewModel.runTransform(text: "request-\(i)", action: .translate))
            try await waitUntil { channels.count == i + 1 }
        }
        for channel in channels.dropLast().reversed() { channel.yield("过期"); channel.finish() }
        channels.last?.yield("最终结果")
        channels.last?.finish()
        try await waitUntil { !self.viewModel.isStreaming }
        XCTAssertEqual(viewModel.displayedMessages.map(\.content), ["最终结果"])
        XCTAssertEqual(viewModel.history.map(\.outputText), ["最终结果"])
    }

    func testConsecutiveTranslationsKeepCompletedCardsWhileShowingOnlyCurrent() async throws {
        viewModel.transformStreamProvider = { _, _, text in
            AsyncThrowingStream { continuation in
                continuation.yield("译:" + text)
                continuation.finish()
            }
        }

        viewModel.runTransform(text: "one", action: .translate)
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "译:one" } }
        XCTAssertEqual(viewModel.displayedMessages.map(\.content), ["译:one"], "翻译模式只显示当前这张")

        viewModel.runTransform(text: "two", action: .translate)
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "译:two" } }

        let cards = viewModel.messages.filter { $0.transformSource != nil }
        XCTAssertEqual(cards.map(\.transformSource), ["one", "two"], "已完成的翻译卡片按时间保留")
        XCTAssertEqual(cards.map(\.content), ["译:one", "译:two"])
        XCTAssertEqual(viewModel.messages.filter(\.hidden).count, 2, "每张历史卡片自己的原文也保留")
        XCTAssertEqual(viewModel.displayedMessages.map(\.content), ["译:two"], "翻译模式只显示当前这张")
        XCTAssertEqual(viewModel.currentTransformCardId, cards.last?.id, "当前动作指向新译文")
        XCTAssertEqual(viewModel.history.count, 2, "旧译文已经进了结果历史，不能丢")
        XCTAssertEqual(Set(viewModel.history.map(\.outputText)), ["译:one", "译:two"])

        viewModel.activeAction = .chat
        XCTAssertEqual(
            viewModel.displayedMessages.map(\.content),
            ["译:one", "译:two"],
            "切回提问后，历史翻译卡片按时间顺序展开"
        )
    }

    func testTranslationModeHidesEarlierChatAndChatModeShowsItInTimeline() async throws {
        viewModel.messages = [
            ChatMessage(role: .user, content: "上面那句怎么理解？"),
            ChatMessage(role: .assistant, content: "旧对话回答"),
        ]
        viewModel.activeAction = .chat
        viewModel.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("译:hello")
                continuation.finish()
            }
        }

        viewModel.runTransform(text: "hello", action: .translate)
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "译:hello" } }

        XCTAssertEqual(viewModel.displayedMessages.count, 1, "翻译模式只看得到本次翻译卡片")
        XCTAssertEqual(viewModel.displayedMessages.first?.transformSource, "hello")
        XCTAssertFalse(viewModel.displayedMessages.contains { $0.content == "旧对话回答" })

        viewModel.activeAction = .chat
        XCTAssertEqual(
            viewModel.displayedMessages.map(\.content),
            ["上面那句怎么理解？", "旧对话回答", "译:hello"],
            "切回提问后完整对话按时间顺序出现，翻译卡片在末尾"
        )
    }

    func testRetranslateKeepsTheOldCardInHistory() async throws {
        let counter = Counter()
        viewModel.transformStreamProvider = { _, _, text in
            counter.increment()
            let n = counter.value
            return AsyncThrowingStream { continuation in
                continuation.yield("第\(n)遍:" + text)
                continuation.finish()
            }
        }

        viewModel.runTransform(text: "hello", action: .translate)
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "第1遍:hello" } }

        viewModel.retranslate()
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "第2遍:hello" } }

        let cards = viewModel.messages.filter { $0.transformSource != nil }
        XCTAssertEqual(cards.map(\.content), ["第1遍:hello", "第2遍:hello"], "重译不删旧译文")
        XCTAssertEqual(viewModel.displayedMessages.map(\.content), ["第2遍:hello"], "重译后只展示新译文")
    }

    func testStartingNewTranslationWhilePreviousIsStreamingSettlesOldCardFirst() async throws {
        let counter = Counter()
        viewModel.transformStreamProvider = { _, _, text in
            counter.increment()
            if text == "first" {
                // 吐一段之后一直挂着，模拟还在流式输出
                return AsyncThrowingStream { continuation in
                    continuation.yield("半截")
                }
            }
            return AsyncThrowingStream { continuation in
                continuation.yield("新的译文")
                continuation.finish()
            }
        }

        // 记录 messages 的每一次变化：旧卡片必须先被标成「已中止」，然后再被收起
        var sawSettledAbortedCard = false
        var sawOldCardRemovedAfterSettle = false
        let cancellable = viewModel.$messages.sink { list in
            if list.contains(where: { $0.transformSource == "first" && $0.content == "半截" && $0.transformState == .aborted }) {
                sawSettledAbortedCard = true
            }
            if sawSettledAbortedCard && !list.contains(where: { $0.transformSource == "first" }) {
                sawOldCardRemovedAfterSettle = true
            }
        }
        defer { cancellable.cancel() }

        viewModel.runTransform(text: "first", action: .translate)
        try await waitUntil { self.viewModel.messages.contains { $0.content == "半截" } }

        viewModel.runTransform(text: "second", action: .translate)
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "新的译文" } }

        XCTAssertTrue(sawSettledAbortedCard, "开始新翻译前，旧的流式卡片必须先按「已中止」收尾")
        XCTAssertTrue(sawOldCardRemovedAfterSettle, "收尾之后旧卡片才从面板收起")

        let cards = viewModel.messages.filter { $0.transformSource != nil }
        XCTAssertEqual(cards.count, 1, "面板只留新卡片")
        XCTAssertEqual(cards.first?.transformSource, "second")
        XCTAssertFalse(viewModel.messages.contains { $0.content == "半截" }, "旧半截不再留在面板")
        XCTAssertEqual(viewModel.history.count, 1, "半截内容不进结果历史")
        XCTAssertEqual(viewModel.history.first?.outputText, "新的译文")
        XCTAssertEqual(counter.value, 2)
    }

    // MARK: - #28 历史点击先看详情

    func testOpeningHistoryRecordShowsDetailWithoutRunningAnything() async throws {
        let counter = Counter()
        viewModel.transformStreamProvider = { _, _, _ in
            counter.increment()
            return AsyncThrowingStream { $0.finish() }
        }
        let record = makeRecord()
        store.add(record)

        viewModel.openHistoryRecord(record)

        XCTAssertEqual(viewModel.historyDetail?.id, record.id, "点历史条目先打开详情")
        XCTAssertTrue(viewModel.messages.isEmpty, "看详情不该多出任何消息或卡片")
        XCTAssertEqual(counter.value, 0, "看详情不触发任何模型调用")
        XCTAssertEqual(store.records.count, 1, "记录还在历史里")
        XCTAssertEqual(store.records.first?.outputText, "你好")

        viewModel.closeHistoryRecord()
        XCTAssertNil(viewModel.historyDetail, "返回之后回到列表")
    }

    func testRegenerateFromHistoryDetailRunsOnlyWhenAsked() async throws {
        let counter = Counter()
        viewModel.transformStreamProvider = { _, _, text in
            counter.increment()
            return AsyncThrowingStream { continuation in
                continuation.yield("重译:" + text)
                continuation.finish()
            }
        }
        let record = makeRecord()
        store.add(record)

        viewModel.openHistoryRecord(record)
        XCTAssertEqual(counter.value, 0, "打开详情不跑模型")

        viewModel.regenerateHistoryRecord(record)
        XCTAssertNil(viewModel.historyDetail, "点了重新生成之后回到面板")

        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "重译:hello" } }
        XCTAssertEqual(counter.value, 1, "只有显式点「重新生成」才会调用模型")
        XCTAssertEqual(viewModel.messages.filter { $0.transformSource == "hello" }.count, 1)
    }

    // MARK: - #29 方向切换有反馈

    func testSelectingDirectionWithoutACardShowsANoticeAndPersists() {
        viewModel.selectDirection(.ja)

        XCTAssertEqual(viewModel.direction, .ja, "当前方向立刻生效")
        XCTAssertEqual(viewModel.notice, "下次翻译将译成 日本語")
        XCTAssertTrue(viewModel.messages.isEmpty, "没有卡片就只提示，不去调模型")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "translation_direction"), "ja", "方向会持久化")
    }

    func testSelectingDirectionWithACardRerunsWithNewDirectionAndKeepsHistory() async throws {
        let counter = Counter()
        viewModel.transformStreamProvider = { _, _, text in
            counter.increment()
            let n = counter.value
            return AsyncThrowingStream { continuation in
                continuation.yield("第\(n)次:" + text)
                continuation.finish()
            }
        }

        viewModel.runTransform(text: "hello", action: .translate)
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content.hasPrefix("第1次:") } }

        viewModel.selectDirection(.ko)

        XCTAssertEqual(viewModel.direction, .ko)
        XCTAssertEqual(viewModel.notice, "正在译成 한국어…")
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content.hasPrefix("第2次:") } }

        let cards = viewModel.messages.filter { $0.transformSource != nil }
        XCTAssertEqual(cards.map(\.content), ["第1次:hello", "第2次:hello"], "切方向重译保留旧译文")
        XCTAssertEqual(viewModel.displayedMessages.map(\.content), ["第2次:hello"], "当前只展示新方向的结果")
        XCTAssertEqual(counter.value, 2)
    }

    func testSelectingDirectionWithNoEngineDoesNotClaimItIsRetranslating() async throws {
        let counter = Counter()
        viewModel.transformStreamProvider = { _, _, text in
            counter.increment()
            return AsyncThrowingStream { continuation in
                continuation.yield("译:" + text)
                continuation.finish()
            }
        }

        viewModel.runTransform(text: "hello", action: .translate)
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "译:hello" } }

        // 引擎没了（例如被删掉 / 停用）
        EngineManager.shared.providers = []
        EngineManager.shared.selectedEngineId = nil

        viewModel.selectDirection(.ja)

        XCTAssertEqual(viewModel.direction, .ja, "方向已经切换")
        XCTAssertEqual(viewModel.notice, "已切换为 日本語，但没有可用的翻译服务", "没有引擎时不能说「正在译成 …」")
        XCTAssertEqual(viewModel.errorAction, .openEngineSettings, "给出「去设置」的动作")
        XCTAssertEqual(counter.value, 1, "没有引擎时不会再发翻译请求")
    }

    func testDirectionDeterminesTheTargetLanguageAndNoticeText() {
        XCTAssertEqual(ChatViewModel.directionNotice(.auto), "下次翻译会自动判断方向（中文译成英文，其余译成中文）")
        XCTAssertEqual(ChatViewModel.directionNotice(.zh), "下次翻译将译成 中文")
        XCTAssertEqual(ChatViewModel.directionNotice(.en), "下次翻译将译成 English")

        viewModel.selectDirection(.ja)
        XCTAssertEqual(viewModel.translationTarget(for: "hello").languageName, "Japanese")
        XCTAssertEqual(viewModel.translationTarget(for: "hello").code, "JA")

        viewModel.selectDirection(.auto)
        XCTAssertEqual(viewModel.translationTarget(for: "hello").languageName, "Simplified Chinese")
        XCTAssertEqual(viewModel.translationTarget(for: "你好").languageName, "English")
    }

    // MARK: - 手动停止不能留下更早那次失败的「重试」

    func testManualStopClearsARetryLeftOverFromAnEarlierFailure() async throws {
        let counter = Counter()
        viewModel.transformStreamProvider = { _, _, text in
            counter.increment()
            if text == "first" {
                return AsyncThrowingStream { continuation in
                    continuation.finish(throwing: URLError(.notConnectedToInternet))
                }
            }
            // 第二段：吐一段之后一直挂着，模拟还在流式输出
            return AsyncThrowingStream { continuation in
                continuation.yield("半截")
            }
        }

        viewModel.runTransform(text: "first", action: .translate)
        try await waitUntil { self.viewModel.errorAction == .retry }

        viewModel.runTransform(text: "second", action: .translate)
        try await waitUntil { self.viewModel.messages.contains { $0.content == "半截" } }

        viewModel.stop()

        XCTAssertNil(viewModel.errorAction, "手动停止后不该留着待重试的错误条")
        let attempts = counter.value
        viewModel.retry()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(counter.value, attempts, "手动停止后不该还能重试到上一段原文")
    }

    func testSuccessfulChatClearsARetryLeftOverFromAnEarlierFailure() async throws {
        let counter = Counter()
        viewModel.chatStreamProvider = { _, _ in
            counter.increment()
            if counter.value == 1 {
                return AsyncThrowingStream { continuation in
                    continuation.finish(throwing: URLError(.notConnectedToInternet))
                }
            }
            return AsyncThrowingStream { continuation in
                continuation.yield("好的")
                continuation.finish()
            }
        }

        viewModel.input = "问题一"
        viewModel.send()
        try await waitUntil { self.viewModel.errorAction == .retry && !self.viewModel.isStreaming }

        viewModel.input = "问题二"
        viewModel.send()
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "好的" } }

        let attempts = counter.value
        viewModel.retry()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(counter.value, attempts, "一次成功的问答之后，不该还能重试到更早的那次失败")
    }

    func testFollowUpSendsOnlySelectedTranslationOnceWithOrWithoutButton() async throws {
        for useButton in [true, false] {
            viewModel.activeAction = .translate
            viewModel.messages = [
                ChatMessage(role: .user, parts: [.text("previous-source")], hidden: true),
                ChatMessage(role: .assistant, parts: [.text("previous-result")], transformSource: "previous-source"),
                ChatMessage(role: .user, parts: [.text("chosen-source")], hidden: true),
                ChatMessage(role: .assistant, parts: [.text("chosen-result")], transformSource: "chosen-source",
                            transformActionId: ChatAction.translate.rawValue)
            ]
            viewModel.adoptLatestTransformCardAsCurrent()
            viewModel.input = "question-marker"
            if useButton { viewModel.askAboutCurrentCard() }
            var sent: [ChatMessage] = []
            viewModel.chatStreamProvider = { _, payload in
                sent = payload.filter { $0.role != .system }
                return AsyncThrowingStream { $0.yield("回答"); $0.finish() }
            }
            XCTAssertTrue(viewModel.send())
            try await waitUntil { !self.viewModel.isStreaming }
            XCTAssertEqual(sent.count, 1)
            let request = try XCTUnwrap(sent.first).content
            XCTAssertFalse(request.contains("previous-"))
            for marker in ["chosen-source", "chosen-result", "question-marker"] {
                XCTAssertEqual(request.components(separatedBy: marker).count, 2, marker)
            }
        }
    }

    func testRemovedFollowUpIsNotReintroducedFromTimeline() async throws {
        viewModel.messages = [
            ChatMessage(role: .user, parts: [.text("keep-local")], hidden: true),
            ChatMessage(role: .assistant, parts: [.text("keep-local-too")], transformSource: "keep-local")
        ]
        viewModel.adoptLatestTransformCardAsCurrent()
        viewModel.askAboutCurrentCard()
        viewModel.context = nil
        viewModel.input = "new-topic"
        var sent: [ChatMessage] = []
        viewModel.chatStreamProvider = { _, payload in
            sent = payload.filter { $0.role != .system }
            return AsyncThrowingStream { $0.yield("回答"); $0.finish() }
        }
        XCTAssertTrue(viewModel.send())
        try await waitUntil { !self.viewModel.isStreaming }
        XCTAssertEqual(sent.map(\.content), ["new-topic"])
    }

    // MARK: - 辅助

    private func makeRecord() -> ResultStore.Record {
        ResultStore.Record(
            id: UUID(),
            kind: .translate,
            sourceText: "hello",
            outputText: "你好",
            engineName: "测试引擎",
            timestamp: Date(),
            imageFile: nil
        )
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
