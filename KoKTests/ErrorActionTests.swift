//
//  ErrorActionTests.swift
//  KoKTests
//
//  每一次失败都要给一个能点的下一步：
//  只有真的可重试的错误才给「重试」，其余给「去设置 / 去授权」。
//

import XCTest
import AppKit

@MainActor
final class ErrorActionTests: XCTestCase {

    private var tempDirectory: URL!
    private var store: ResultStore!
    private var viewModel: ChatViewModel!
    private var pasteboard: NSPasteboard!

    override func setUp() async throws {
        try await super.setUp()

        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-erroraction-\(UUID().uuidString)", isDirectory: true)
        store = ResultStore(directory: tempDirectory)
        viewModel = ChatViewModel(
            resultStore: store,
            conversationStore: ConversationStore(directory: tempDirectory.appendingPathComponent("conversation", isDirectory: true))
        )
        pasteboard = NSPasteboard(name: NSPasteboard.Name("KoKTests-erroraction-\(UUID().uuidString)"))
        viewModel.pasteboard = pasteboard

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

    // MARK: - 没有引擎 → 去设置（重试是空操作）

    func testMissingEngineOffersSettingsInsteadOfRetry() {
        EngineManager.shared.providers = []
        EngineManager.shared.selectedEngineId = nil

        viewModel.runTransform(text: "hello", action: .translate)

        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.errorAction, .openEngineSettings, "没有引擎时「重试」是空操作，要给「去设置」")
    }

    // MARK: - 模型不存在 → 去设置

    func testModelNotFoundOffersSettingsInsteadOfRetry() async throws {
        viewModel.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.finish(throwing: ServiceError.apiError(
                    "测试引擎",
                    #"{"error":{"message":"model not found","code":404}}"#
                ))
            }
        }

        viewModel.runTransform(text: "hello", action: .translate)
        try await waitUntil { self.viewModel.errorMessage != nil }

        XCTAssertEqual(viewModel.errorAction, .openEngineSettings)
        XCTAssertTrue(
            viewModel.errorMessage?.contains("这个模型不存在") == true,
            "404 要说人话，不要甩原始 JSON"
        )
    }

    // MARK: - 网络失败 → 重试

    func testNetworkFailureStillOffersRetry() async throws {
        viewModel.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.finish(throwing: URLError(.notConnectedToInternet))
            }
        }

        viewModel.runTransform(text: "hello", action: .translate)
        try await waitUntil { self.viewModel.errorMessage != nil }

        XCTAssertEqual(viewModel.errorAction, .retry, "拔网线这种错重试是有意义的")
    }

    // MARK: - 抓不到选区：给提示，并把上一轮的卡片收起来

    func testCaptureFailureWithoutAccessibilityOffersGrantAction() {
        viewModel.messages = [makeCard("旧译文"), hiddenSource("hello")]

        viewModel.handleCaptureFailure(accessibilityTrusted: false)

        XCTAssertEqual(viewModel.errorAction, .grantAccessibility)
        XCTAssertTrue(
            viewModel.messages.filter { $0.transformSource != nil || $0.hidden }.isEmpty,
            "上一轮的卡片（含隐藏的原文）要收起来"
        )
    }

    func testCaptureFailureWithAccessibilityClearsOldCardsButKeepsChat() {
        viewModel.messages = [
            makeCard("旧译文"),
            hiddenSource("hello"),
            ChatMessage(role: .user, content: "问答里的一句话")
        ]

        viewModel.handleCaptureFailure(accessibilityTrusted: true)

        XCTAssertEqual(viewModel.errorAction, .openGeneralSettings)
        XCTAssertTrue(viewModel.messages.filter { $0.transformSource != nil || $0.hidden }.isEmpty)
        XCTAssertEqual(viewModel.messages.count, 1, "问答消息不动——那可能是用户还在进行的对话")
    }

    // MARK: - 空态：没有可用模型时提示去设置

    func testNeedsEngineSetupReflectsAvailableEngines() {
        EngineManager.shared.providers = []
        XCTAssertTrue(viewModel.needsEngineSetup, "没有任何可用模型时，空态要提示去设置")
    }

    // MARK: - 服务商错误分类

    func testAPIProblemClassification() {
        XCTAssertEqual(APIProblem(detail: "HTTP 404"), .modelNotFound)
        XCTAssertEqual(APIProblem(detail: "HTTP 401 unauthorized"), .invalidKey)
        XCTAssertEqual(APIProblem(detail: "HTTP 429 too many requests"), .rateLimited)
        XCTAssertEqual(APIProblem(detail: "insufficient balance"), .insufficientBalance)
        XCTAssertEqual(APIProblem(detail: "HTTP 503 service unavailable"), .serviceUnavailable)
        XCTAssertEqual(APIProblem(detail: "context_length_exceeded"), .contextTooLong)
        XCTAssertEqual(APIProblem(detail: "something else"), .unknown)

        // 换模型 / 换 Key 才能解决的，不该给「重试」
        XCTAssertTrue(APIProblem(detail: "HTTP 404").needsEngineSettings)
        XCTAssertTrue(APIProblem(detail: "HTTP 401").needsEngineSettings)
        XCTAssertFalse(APIProblem(detail: "HTTP 429").needsEngineSettings)
        XCTAssertFalse(APIProblem(detail: "HTTP 503").needsEngineSettings)

        XCTAssertTrue(ServiceError.apiError("x", "HTTP 404").needsEngineSettings)
        XCTAssertTrue(ServiceError.missingAPIKey("x").needsEngineSettings)
        XCTAssertFalse(ServiceError.emptyResponse("x").needsEngineSettings)
    }

    // MARK: - 辅助

    private func makeCard(_ text: String) -> ChatMessage {
        ChatMessage(
            role: .assistant,
            parts: [.text(text)],
            transformSource: "hello",
            transformActionId: ChatAction.translate.rawValue
        )
    }

    private func hiddenSource(_ text: String) -> ChatMessage {
        ChatMessage(role: .user, parts: [.text(text)], hidden: true)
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
