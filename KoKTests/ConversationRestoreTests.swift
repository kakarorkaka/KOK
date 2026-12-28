//
//  ConversationRestoreTests.swift
//  KoKTests
//
//  「退出后保留当前对话」打开时，重启后恢复出来的变换卡片必须还带着收尾状态。
//  否则一张「（处理失败）」会变回可以替换回原文的完整卡片——正是这一轮要堵的行为。
//
//  测试全部指向临时目录，不碰用户真实保存的对话；剪贴板用独立命名的那一个。
//

import XCTest
import AppKit

@MainActor
final class ConversationRestoreTests: XCTestCase {

    private var tempDirectory: URL!
    private var conversationDirectory: URL!
    private var resultStore: ResultStore!
    private var pasteboard: NSPasteboard!
    private var previousKeepConversation = false

    override func setUp() async throws {
        try await super.setUp()

        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-conversation-\(UUID().uuidString)", isDirectory: true)
        conversationDirectory = tempDirectory.appendingPathComponent("conversation", isDirectory: true)
        resultStore = ResultStore(directory: tempDirectory.appendingPathComponent("results", isDirectory: true))
        pasteboard = NSPasteboard(name: NSPasteboard.Name("KoKTests-restore-\(UUID().uuidString)"))

        // 打开「退出后保留当前对话」。测试进程用的是自己的偏好设置域，不会动 App 的配置。
        previousKeepConversation = UserDefaults.standard.bool(forKey: "keep_conversation")
        UserDefaults.standard.set(true, forKey: "keep_conversation")

        let model = ProviderModel(id: UUID(), name: "测试模型", modelName: "test-model", isEnabled: true)
        let provider = Provider(
            id: UUID(),
            name: "测试服务商",
            type: .openAICompatible,
            apiURL: "https://example.invalid/v1/chat/completions",
            apiKey: "test-key",
            isEnabled: true,
            models: [model]
        )
        EngineManager.shared.providers = [provider]
        EngineManager.shared.selectedEngineId = model.id
        EngineManager.shared.chatEngineId = model.id
    }

    override func tearDown() async throws {
        UserDefaults.standard.set(previousKeepConversation, forKey: "keep_conversation")
        EngineManager.shared.providers = []
        EngineManager.shared.selectedEngineId = nil
        EngineManager.shared.chatEngineId = nil
        try? FileManager.default.removeItem(at: tempDirectory)
        try await super.tearDown()
    }

    /// 每次都新建一个视图模型，等价于「重启 App」
    private func makeViewModel() -> ChatViewModel {
        let viewModel = ChatViewModel(
            resultStore: resultStore,
            conversationStore: ConversationStore(directory: conversationDirectory)
        )
        viewModel.pasteboard = pasteboard
        return viewModel
    }

    // MARK: - 失败卡片：重启后仍不可替换、不可复制、不碰剪贴板

    func testRestoredFailedCardStaysUnreplaceableAndUncopyable() async throws {
        let first = makeViewModel()
        first.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.finish(throwing: URLError(.notConnectedToInternet))
            }
        }
        first.runTransform(text: "hello", action: .translate)
        try await waitUntil { first.messages.contains { $0.transformState == .failed } }
        try await waitForArchive()

        let restored = makeViewModel()
        let card = try XCTUnwrap(restored.messages.last(where: { $0.transformSource != nil }))
        XCTAssertEqual(card.transformState, .failed, "恢复出来的失败卡片必须还带着失败标记")
        XCTAssertFalse(card.canReplaceSource, "恢复出来的失败卡片不能替换回原文")
        XCTAssertFalse(card.canCopyContent, "恢复出来的失败卡片不能被复制")

        let before = pasteboard.changeCount
        restored.replaceSelection()
        restored.copyLastResult()
        XCTAssertEqual(pasteboard.changeCount, before, "恢复出来的失败卡片不能碰剪贴板")
    }

    // MARK: - 中止卡片：重启后仍标「已中止」，半截内容不会冒充完整译文

    func testRestoredAbortedCardKeepsItsMarker() async throws {
        let first = makeViewModel()
        first.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("半截")
            }
        }
        first.runTransform(text: "hello world", action: .translate)
        try await waitUntil { first.messages.contains { $0.content == "半截" } }
        first.stop()
        try await waitForArchive()

        let restored = makeViewModel()
        let card = try XCTUnwrap(restored.messages.last(where: { $0.transformSource != nil }))
        XCTAssertEqual(card.content, "半截")
        XCTAssertEqual(card.transformState, .aborted, "恢复出来的半截译文必须仍标「已中止」")
        XCTAssertFalse(card.canReplaceSource)
    }

    // MARK: - 旧版存档（没有状态字段）：保守降级

    func testLegacyStoredCardsAreRestoredConservatively() async throws {
        // 手写一份没有 transformState 字段的旧版存档
        let legacyJSON = """
        [
          {"role":"assistant","text":"（处理失败）","hidden":false,"transformSource":"hello","transformActionId":"translate"},
          {"role":"assistant","text":"半截译文","hidden":false,"transformSource":"hello world","transformActionId":"translate"}
        ]
        """
        try writeArchive(legacyJSON)

        let restored = makeViewModel()
        let cards = restored.messages.filter { $0.transformSource != nil }
        XCTAssertEqual(cards.count, 2)

        // 认得出失败说明 → 按失败恢复：不可替换、不可复制
        XCTAssertEqual(cards[0].transformState, .failed)
        XCTAssertFalse(cards[0].canReplaceSource)
        XCTAssertFalse(cards[0].canCopyContent)

        // 其余旧卡片 → 保守按「未完成」恢复：不可替换，但内容本身可以复制
        XCTAssertEqual(cards[1].transformState, .truncated)
        XCTAssertFalse(cards[1].canReplaceSource)
        XCTAssertTrue(cards[1].canCopyContent)
    }

    // MARK: - 正常完成的卡片：重启后仍可替换、仍显示完整

    func testRestoredCompletedCardCanCopyButNeverReplace() async throws {
        let first = makeViewModel()
        first.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("你好，世界")
                continuation.finish()
            }
        }
        first.runTransform(text: "hello world", action: .translate)
        try await waitUntil {
            first.messages.contains { $0.transformSource != nil && $0.transformState == nil && !$0.content.isEmpty }
        }
        try await waitForArchive()

        let restored = makeViewModel()
        let card = try XCTUnwrap(restored.messages.last(where: { $0.transformSource != nil }))
        XCTAssertNil(card.transformState, "正常完成的卡片重启后必须仍然是完整状态")
        XCTAssertEqual(card.content, "你好，世界")
        XCTAssertFalse(card.canReplaceSource, "重启后无法确认原选区，只能复制")
        XCTAssertTrue(card.canCopyContent)
        XCTAssertEqual(restored.currentTransformCardId, card.id, "恢复后最近的译文卡仍是当前卡片")
        XCTAssertTrue(restored.hasTransformCard)
    }

    // MARK: - 存档里必须真的带状态字段（不能靠启发式蒙对）

    func testArchiveAlwaysCarriesTransformState() async throws {
        let first = makeViewModel()
        first.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("你好，世界")
                continuation.finish()
            }
        }
        first.runTransform(text: "hello world", action: .translate)
        try await waitUntil { first.messages.contains { $0.transformSource != nil && !$0.content.isEmpty } }
        try await waitForArchive()

        let data = try Data(contentsOf: conversationDirectory.appendingPathComponent("conversation.json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let card = try XCTUnwrap(json.last(where: { $0["transformSource"] != nil }))
        XCTAssertEqual(
            card["transformState"] as? String, "complete",
            "完整完成的卡片也必须显式写出状态，不能靠「字段缺失」表示完整"
        )
    }

    // MARK: - 流式中途落盘（退出 / 强退 / 崩溃）：重启后不能当成完整结果

    func testCardThatWasStillStreamingWhenSavedIsRestoredAsIncomplete() async throws {
        let first = makeViewModel()
        // 吐一段之后一直挂着，模拟「还在流式输出」
        first.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("半截")
            }
        }
        first.runTransform(text: "hello world", action: .translate)
        try await waitUntil { first.messages.contains { $0.content == "半截" } }

        // 不点停止、不等它结束：等存档里出现这张卡（此刻它还在跑）
        try await waitForArchive()

        let restored = makeViewModel()
        let card = try XCTUnwrap(restored.messages.last(where: { $0.transformSource != nil }))
        XCTAssertEqual(card.content, "半截", "已经流出的内容要保留")
        XCTAssertEqual(card.transformState, .interrupted, "流式中途落盘的卡片必须标成未完成")
        XCTAssertFalse(card.canReplaceSource, "不能替换回原文")
        XCTAssertFalse(card.canCopyContent, "不能复制")

        let before = pasteboard.changeCount
        restored.replaceSelection()
        restored.copyLastResult()
        XCTAssertEqual(pasteboard.changeCount, before, "不能碰剪贴板")
    }

    // MARK: - 未知状态值不能让整份对话消失（将来新增状态后回退旧版本 / 存档被改坏）

    func testUnknownStateValueDoesNotWipeTheConversation() async throws {
        try writeArchive("""
        [
          {"role":"assistant","text":"你好，世界","hidden":false,"transformSource":"hello","transformActionId":"translate","transformState":"paused"},
          {"role":"user","text":"下一句","hidden":false}
        ]
        """)

        let restored = makeViewModel()
        XCTAssertEqual(restored.messages.count, 2, "未知状态值不能让整份对话消失")

        let card = try XCTUnwrap(restored.messages.first { $0.transformSource != nil })
        XCTAssertEqual(card.transformState, .truncated, "未知状态值按旧存档保守降级")
        XCTAssertFalse(card.canReplaceSource)
    }

    // MARK: - 一条坏掉的消息只丢它自己

    func testOneMalformedMessageDoesNotWipeTheConversation() async throws {
        try writeArchive("""
        [
          {"role":"assistant","text":"（处理失败）","hidden":false,"transformSource":"hello","transformActionId":"translate","transformState":"failed"},
          {"role":42,"text":"坏掉的一条"}
        ]
        """)

        let restored = makeViewModel()
        XCTAssertEqual(restored.messages.count, 1, "坏掉的那条只丢它自己")

        let card = try XCTUnwrap(restored.messages.first { $0.transformSource != nil })
        XCTAssertEqual(card.transformState, .failed)
    }

    // MARK: - 数组里混入标量 / null：不能崩进程，也不能让整份对话消失

    func testScalarAndNullElementsDoNotCrashOrWipeTheConversation() async throws {
        try writeArchive("""
        [
          {"role":"assistant","text":"你好，世界","hidden":false,"transformSource":"hello","transformActionId":"translate","transformState":"complete"},
          "字符串",
          17,
          null,
          true,
          {"role":"user","text":"下一句","hidden":false}
        ]
        """)

        let restored = makeViewModel()
        XCTAssertEqual(restored.messages.count, 2, "标量 / null 元素只丢它们自己")

        let card = try XCTUnwrap(restored.messages.first { $0.transformSource != nil })
        XCTAssertNil(card.transformState, "完整完成的卡片不受影响")
        XCTAssertTrue(card.canCopyContent)
        XCTAssertFalse(card.canReplaceSource)
    }

    // MARK: - 状态字段类型不对：保守降级

    func testStateWithWrongTypeDegradesConservatively() async throws {
        try writeArchive("""
        [
          {"role":"assistant","text":"你好，世界","hidden":false,"transformSource":"hello","transformActionId":"translate","transformState":42},
          {"role":"user","text":"下一句","hidden":false}
        ]
        """)

        let restored = makeViewModel()
        XCTAssertEqual(restored.messages.count, 2, "类型不对不能让整份对话消失")

        let card = try XCTUnwrap(restored.messages.first { $0.transformSource != nil })
        XCTAssertEqual(card.transformState, .truncated, "类型不对按旧存档保守降级")
        XCTAssertFalse(card.canReplaceSource)
    }

    // MARK: - 最新那张卡不可复制时，不能退回去复制更早的答案

    func testInterruptedCardLastDoesNotFallBackToAnEarlierResult() async throws {
        try writeArchive("""
        [
          {"role":"assistant","text":"你好，世界","hidden":false,"transformSource":"hello","transformActionId":"translate","transformState":"complete"},
          {"role":"assistant","text":"半截","hidden":false,"transformSource":"hello world","transformActionId":"translate","transformState":"interrupted"}
        ]
        """)

        let restored = makeViewModel()
        XCTAssertEqual(restored.messages.count, 2)

        let before = pasteboard.changeCount
        restored.copyLastResult()

        XCTAssertNotNil(restored.notice, "最新那张卡不可复制时要给提示，而不是悄悄复制更早的答案")
        XCTAssertEqual(pasteboard.changeCount, before, "剪贴板不能被动到")
    }

    // MARK: - 成功收尾后必须再落一次盘

    func testCompletedCardIsArchivedAsCompleteWhenTheStreamEndsLate() async throws {
        let first = makeViewModel()
        first.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("你好，世界")
                Task {
                    // 最后一段与「流真正结束」隔得比 800ms 防抖还久：
                    // 中间那次落盘读到的还是正在跑的 id，会写成 interrupted
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    continuation.finish()
                }
            }
        }
        first.runTransform(text: "hello world", action: .translate)
        try await waitUntil { first.messages.contains { $0.content == "你好，世界" } }
        try await waitUntil { !first.isStreaming }

        // 收尾后补的那次落盘：存档里这张卡最终必须是 complete
        try await waitForArchiveState("complete")
    }

    // MARK: - 问答流式中途退出：标「内容不完整」，不能复制、不能带进下一次请求

    func testRestoredIncompleteAnswerIsMarkedAndNotCopyable() async throws {
        try writeArchive("""
        [
          {"role":"user","text":"上一个问题","hidden":false},
          {"role":"assistant","text":"半截回答","hidden":false,"incomplete":true},
          {"role":"user","text":"下一个问题","hidden":false}
        ]
        """)

        let restored = makeViewModel()
        let answer = try XCTUnwrap(restored.messages.first { $0.role == .assistant })
        XCTAssertTrue(answer.incomplete, "流式中途退出的回答恢复后必须标成不完整")
        XCTAssertFalse(answer.canCopyContent, "不完整的回答不能当成完整内容复制")

        let before = pasteboard.changeCount
        restored.copyLastResult()
        XCTAssertNotNil(restored.notice, "最新那条不完整时要给提示，而不是悄悄复制别的")
        XCTAssertEqual(pasteboard.changeCount, before, "剪贴板不能被动到")
    }

    func testIncompleteAnswerIsNotCarriedIntoTheNextRequest() async throws {
        try writeArchive("""
        [
          {"role":"user","text":"上一个问题","hidden":false},
          {"role":"assistant","text":"半截回答","hidden":false,"incomplete":true},
          {"role":"user","text":"下一个问题","hidden":false}
        ]
        """)

        let restored = makeViewModel()
        let payload = restored.buildPayload()

        XCTAssertFalse(payload.contains { $0.incomplete }, "不完整的回答不能带进下一次请求的上下文")
        XCTAssertTrue(payload.contains { $0.content == "下一个问题" }, "其它消息照常带上")
    }

    func testMessageStillStreamingIsArchivedAsIncomplete() {
        let running = UUID()
        let streaming = ChatMessage(id: running, role: .assistant, parts: [.text("半截回答")])
        XCTAssertEqual(
            ChatViewModel.storableMessage(streaming, runningCardId: nil, runningChatId: running)?.incomplete,
            true,
            "还在流式输出就落盘时必须写成不完整"
        )

        let settled = ChatMessage(id: UUID(), role: .assistant, parts: [.text("完整回答")])
        XCTAssertEqual(
            ChatViewModel.storableMessage(settled, runningCardId: nil, runningChatId: running)?.incomplete,
            false,
            "已经收尾的回答不受影响"
        )
    }

    // MARK: - 辅助

    /// 轮询等存档里变换卡片的状态变成期望值
    private func waitForArchiveState(_ expected: String, timeout: TimeInterval = 5) async throws {
        let url = conversationDirectory.appendingPathComponent("conversation.json")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let data = try? Data(contentsOf: url),
               let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
               let card = items.last(where: { $0["transformSource"] != nil }),
               card["transformState"] as? String == expected {
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("等待存档状态 \(expected) 超时")
    }

    private func writeArchive(_ json: String) throws {
        try FileManager.default.createDirectory(at: conversationDirectory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: conversationDirectory.appendingPathComponent("conversation.json"))
    }

    /// 轮询等存档落盘：等的是「文件里已经出现变换卡片」，不是固定睡一觉。
    /// 固定睡 1.2 秒只剩 400ms 余量，CI 高负载下会 flaky。
    private func waitForArchive(timeout: TimeInterval = 5) async throws {
        let url = conversationDirectory.appendingPathComponent("conversation.json")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let data = try? Data(contentsOf: url),
               let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
               items.contains(where: { $0["transformSource"] != nil }) {
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("等待存档落盘超时")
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
