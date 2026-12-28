//
//  TransformCardTests.swift
//  KoKTests
//
//  变换卡片的收尾规则：失败 / 中止 / 未完成的卡片不能替换回原文，
//  半截译文不能冒充完整结果写进结果历史。
//
//  测试不联网：transformStreamProvider 注入一个可控的流。
//  测试也不碰用户数据：结果历史指向临时目录，剪贴板只读 changeCount。
//

import XCTest
import AppKit

@MainActor
final class TransformCardTests: XCTestCase {

    private var tempDirectory: URL!
    private var store: ResultStore!
    private var viewModel: ChatViewModel!
    /// 独立的命名剪贴板：即使断言回归，也不会写进用户正在用的通用剪贴板
    private var pasteboard: NSPasteboard!
    
    override func setUp() async throws {
        try await super.setUp()
        
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-tests-\(UUID().uuidString)", isDirectory: true)
        store = ResultStore(directory: tempDirectory)
        viewModel = ChatViewModel(
            resultStore: store,
            conversationStore: ConversationStore(directory: tempDirectory.appendingPathComponent("conversation", isDirectory: true))
        )
        pasteboard = NSPasteboard(name: NSPasteboard.Name("KoKTests-transform-\(UUID().uuidString)"))
        viewModel.pasteboard = pasteboard

        // 给一个可用引擎。请求不会真的发出去：流来源在每个测试里被替换。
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
        EngineManager.shared.providers = []
        EngineManager.shared.selectedEngineId = nil
        EngineManager.shared.chatEngineId = nil
        try? FileManager.default.removeItem(at: tempDirectory)
        try await super.tearDown()
    }

    // MARK: - 安全网：测试进程不能和正在运行的 KoK 共用配置

    func testTestProcessDoesNotSharePreferencesWithTheRunningApp() {
        // 引擎 / 快捷键 / 结果历史都读 UserDefaults 与 Application Support。
        // 如果测试进程的域和 App 一样，这些测试就会读到、甚至写到用户真实配置。
        XCTAssertNotEqual(Bundle.main.bundleIdentifier, "Translator-App.KoK")
    }

    // MARK: - #1 失败卡片不能替换、不能复制

    func testFailedCardCannotBeReplacedOrCopied() async throws {
        viewModel.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.finish(throwing: URLError(.notConnectedToInternet))
            }
        }

        let pasteboardBefore = pasteboard.changeCount

        viewModel.runTransform(text: "hello", action: .translate)
        try await waitUntil { self.lastCard?.transformState != nil }

        let card = try XCTUnwrap(lastCard)
        XCTAssertEqual(card.transformState, .failed)
        XCTAssertFalse(card.canReplaceSource, "失败卡片不能替换回原文")
        XCTAssertFalse(card.canCopyContent, "失败卡片不能被 ⌘C 复制")

        // ⌘↩ 与 ⌘C 都必须什么都不做：原文不变、剪贴板不变
        viewModel.replaceSelection()
        viewModel.copyLastResult()
        XCTAssertEqual(pasteboard.changeCount, pasteboardBefore, "剪贴板不能被动到")
        XCTAssertNotNil(viewModel.notice, "按了没反应要有一句提示")

        XCTAssertTrue(viewModel.history.isEmpty, "失败的结果不该进历史")
    }

    // MARK: - #10 停止时保留半截译文

    func testStoppingKeepsThePartialTranslation() async throws {
        // 吐两段之后一直挂着，模拟「还在流」
        viewModel.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("你好")
                continuation.yield("，世界")
            }
        }

        viewModel.runTransform(text: "hello world", action: .translate)
        try await waitUntil { self.lastCard?.content == "你好，世界" }

        viewModel.stop()

        let card = try XCTUnwrap(lastCard)
        XCTAssertEqual(card.content, "你好，世界", "已经流出的内容必须留住")
        XCTAssertEqual(card.transformState, .aborted)
        XCTAssertFalse(card.canReplaceSource, "半截译文不能写回原文")
        XCTAssertTrue(card.canCopyContent, "内容本身仍然可以复制")
        XCTAssertTrue(viewModel.history.isEmpty, "半截译文不该进历史")
    }

    // MARK: - #11 流式中断标「未完成」

    func testInterruptedStreamIsMarkedIncompleteAndNotArchived() async throws {
        viewModel.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("你好")
                continuation.finish(throwing: URLError(.networkConnectionLost))
            }
        }

        viewModel.runTransform(text: "hello", action: .translate)
        try await waitUntil { self.lastCard?.transformState != nil }

        let card = try XCTUnwrap(lastCard)
        XCTAssertEqual(card.content, "你好", "已译出的部分要保留")
        XCTAssertEqual(card.transformState, .truncated)
        XCTAssertFalse(card.canReplaceSource)
        XCTAssertTrue(viewModel.history.isEmpty, "未完成的译文不能当成完整结果写进历史")
        XCTAssertNotNil(viewModel.errorMessage, "要让用户知道这次中断了")
    }

    // MARK: - 正常完成：可以替换、也进历史

    func testCompletedCardWithoutOriginCanBeCopiedAndIsArchived() async throws {
        viewModel.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("你好，世界")
                continuation.finish()
            }
        }

        viewModel.runTransform(text: "hello world", action: .translate)
        try await waitUntil { !self.viewModel.isStreaming && self.lastCard?.content.isEmpty == false }

        let card = try XCTUnwrap(lastCard)
        XCTAssertNil(card.transformState, "正常完成的卡片没有收尾标记")
        XCTAssertFalse(card.canReplaceSource)
        XCTAssertTrue(card.canCopyContent)
        XCTAssertEqual(viewModel.history.count, 1)
        XCTAssertEqual(viewModel.history.first?.outputText, "你好，世界")
    }

    // MARK: - 辅助

    private var lastCard: ChatMessage? {
        viewModel.messages.last(where: { $0.transformSource != nil })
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
