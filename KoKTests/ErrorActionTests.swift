//
//  ErrorActionTests.swift
//  KoKTests
//
//  每一次失败都要给一个能点的下一步：
//  只有真的可重试的错误才给「重试」，其余给「去设置 / 去授权」。
//

import XCTest
import AppKit
import AVFoundation
import Speech

@MainActor
final class ErrorActionTests: XCTestCase {

    /// 闭包按值捕获局部变量，用引用类型才看得见改动。
    /// 标 nonisolated：默认 MainActor 隔离的类在同步测试方法结束时释放会撞上隔离析构。
    nonisolated final class CallCounter {
        private(set) var count = 0
        func fire() { count += 1 }
    }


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

    // MARK: - 抓不到选区：给提示，已完成历史保留、但本次动作不显示旧卡片

    func testCaptureFailureWithoutAccessibilityOffersGrantAction() {
        viewModel.activeAction = .translate
        viewModel.messages = [hiddenSource("hello"), makeCard("旧译文")]
        viewModel.adoptLatestTransformCardAsCurrent()

        viewModel.handleCaptureFailure(accessibilityTrusted: false)

        XCTAssertEqual(viewModel.errorAction, .grantAccessibility)
        XCTAssertEqual(viewModel.messages.filter { $0.transformSource != nil }.count, 1, "已完成的翻译历史保留")
        XCTAssertEqual(viewModel.messages.filter(\.hidden).count, 1, "历史卡片隐藏的原文也保留")
        XCTAssertTrue(viewModel.displayedMessages.isEmpty, "这次没抓到文字，翻译模式不能把旧译文当成新结果")
        XCTAssertNil(viewModel.currentTransformCardId)
        XCTAssertFalse(viewModel.hasTransformCard, "旧历史卡片不能响应这次动作的替换快捷键")
        viewModel.activeAction = .chat
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertNil(viewModel.errorAction)
    }

    func testCaptureNoticesAreNeutralAndNeverSubmitInvalidInput() {
        viewModel.activeAction = .translate
        for (failure, word) in [(SelectionProvider.Failure.secure, "安全"), (.timeout, "及时"), (.unsupported, "纯文字")] {
            viewModel.handleCaptureFailure(accessibilityTrusted: true, failure: failure)
            XCTAssertTrue(viewModel.captureHint?.contains(word) == true)
            XCTAssertNil(viewModel.errorMessage)
        }
        viewModel.translateManualText("   ")
        viewModel.translateManualText(String(repeating: "a", count: SelectionProvider.maxTextLength + 1))
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertFalse(viewModel.isStreaming)
        viewModel.noteRoundWithoutCapture()
        XCTAssertNil(viewModel.captureHint)
    }

    func testCaptureFailureWithAccessibilityKeepsHistoryAndChat() {
        viewModel.activeAction = .translate
        viewModel.messages = [
            hiddenSource("hello"),
            makeCard("旧译文"),
            ChatMessage(role: .user, content: "问答里的一句话")
        ]
        viewModel.adoptLatestTransformCardAsCurrent()

        viewModel.handleCaptureFailure(accessibilityTrusted: true)

        XCTAssertNil(viewModel.errorAction, "用户已经选中了文字时，不需要一个无关的「去设置」按钮")
        XCTAssertEqual(viewModel.messages.count, 3, "已完成的翻译卡片、原文和问答消息都保留")
        XCTAssertEqual(viewModel.messages.filter { $0.transformSource != nil }.count, 1)
        XCTAssertTrue(viewModel.displayedMessages.isEmpty, "翻译模式看不到旧历史")
        XCTAssertNil(viewModel.currentTransformCardId)

        viewModel.activeAction = .chat
        XCTAssertEqual(viewModel.displayedMessages.count, 2, "切到提问后历史问答和翻译卡片一起出现")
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
        XCTAssertEqual(
            APIProblem(detail: #"HTTP 429: {"error":{"code":"kok_quota_exceeded"}}"#),
            .builtinQuotaExceeded
        )
        XCTAssertEqual(
            APIProblem(detail: #"HTTP 400: {"error":{"code":"kok_context_too_long"}}"#),
            .contextTooLong
        )
        XCTAssertEqual(APIProblem(detail: "something else"), .unknown)

        // 换模型 / 换 Key 才能解决的，不该给「重试」
        XCTAssertTrue(APIProblem(detail: "HTTP 404").needsEngineSettings)
        XCTAssertTrue(APIProblem(detail: "HTTP 401").needsEngineSettings)
        XCTAssertTrue(APIProblem(detail: "kok_quota_exceeded").needsEngineSettings)
        XCTAssertFalse(APIProblem(detail: "HTTP 429").needsEngineSettings)
        XCTAssertFalse(APIProblem(detail: "HTTP 503").needsEngineSettings)

        XCTAssertTrue(ServiceError.apiError("x", "HTTP 404").needsEngineSettings)
        XCTAssertTrue(ServiceError.missingAPIKey("x").needsEngineSettings)
        XCTAssertFalse(ServiceError.emptyResponse("x").needsEngineSettings)
    }

    // MARK: - 看门狗超时后的「重试」必须重试这次翻译

    func testWatchdogTimeoutRetryRetriesThisTranslation() async throws {
        viewModel.stallTimeout = 0.1

        let attempts = CallCounter()
        viewModel.transformStreamProvider = { _, _, _ in
            attempts.fire()
            if attempts.count == 1 {
                // 第一次：吐一段之后挂住，等看门狗超时
                return AsyncThrowingStream { continuation in
                    continuation.yield("半截")
                }
            }
            return AsyncThrowingStream { continuation in
                continuation.yield("完整译文")
                continuation.finish()
            }
        }

        viewModel.runTransform(text: "hello", action: .translate)
        // 看门狗每 5 秒轮询一次，所以这里要等得比 3 秒久
        try await waitUntil({ self.viewModel.errorAction == .retry && !self.viewModel.isStreaming }, timeout: 15)
        XCTAssertEqual(attempts.count, 1)

        // 点「重试」：必须是重试这次翻译，而不是 regenerate()
        // （regenerate 会删掉失败卡片、改用对话引擎重发一次普通回答）
        viewModel.performErrorAction()
        try await waitUntil { !self.viewModel.isStreaming }

        XCTAssertEqual(attempts.count, 2, "「重试」要重新跑一次变换流")
        let card = try XCTUnwrap(viewModel.messages.last(where: { $0.transformSource != nil }))
        XCTAssertEqual(card.transformSource, "hello", "重试的是同一段原文")
        XCTAssertEqual(card.content, "完整译文")
    }

    // MARK: - 问答看门狗超时：已经流出内容的回答必须标 incomplete

    func testChatWatchdogTimeoutMarksTheAnswerIncomplete() async throws {
        viewModel.stallTimeout = 0.1
        viewModel.chatStreamProvider = { _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield("半截回答")
            }
        }

        viewModel.input = "问题"
        viewModel.send()
        try await waitUntil({ self.viewModel.errorAction == .retry && !self.viewModel.isStreaming }, timeout: 15)

        let answer = try XCTUnwrap(viewModel.messages.last(where: { $0.role == .assistant }))
        XCTAssertEqual(answer.content, "半截回答")
        XCTAssertTrue(answer.incomplete, "看门狗中止时已经流出内容，这条回答必须标成不完整")
        XCTAssertFalse(answer.canCopyContent, "不完整的回答不能当成完整内容复制")
    }

    // MARK: - 状态码必须始终进 detail，带响应体的 404 / 401 才能分类

    func testStatusCodeAlwaysEndsUpInTheErrorDetail() {
        XCTAssertEqual(LLMClient.apiErrorDetail(statusCode: 404, body: ""), "HTTP 404")
        XCTAssertEqual(
            LLMClient.apiErrorDetail(statusCode: 404, body: "<html><body>Not Found</body></html>"),
            "HTTP 404: <html><body>Not Found</body></html>"
        )
        XCTAssertEqual(
            LLMClient.apiErrorDetail(statusCode: 401, body: #"{"error":{"message":"Authentication Fails"}}"#),
            #"HTTP 401: {"error":{"message":"Authentication Fails"}}"#
        )
    }

    func testStatusCodeWithResponseBodyIsClassified() {
        // 真实流量：带响应体，且正文里没有那几个英文关键词
        XCTAssertEqual(
            APIProblem(detail: LLMClient.apiErrorDetail(statusCode: 404, body: "<html>Not Found</html>")),
            .modelNotFound
        )
        XCTAssertEqual(
            APIProblem(detail: LLMClient.apiErrorDetail(statusCode: 401, body: "Authentication Fails")),
            .invalidKey
        )
        XCTAssertEqual(
            APIProblem(detail: LLMClient.apiErrorDetail(statusCode: 400, body: #"{"error":"Invalid request"}"#)),
            .badRequest
        )
        XCTAssertEqual(APIProblem(detail: LLMClient.apiErrorDetail(statusCode: 429, body: "slow down")), .rateLimited)
        XCTAssertEqual(
            APIProblem(detail: LLMClient.apiErrorDetail(statusCode: 502, body: "bad gateway")),
            .serviceUnavailable
        )
    }

    func testModelNotFoundWithResponseBodyOffersSettingsInsteadOfRetry() async throws {
        viewModel.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { continuation in
                continuation.finish(throwing: ServiceError.apiError(
                    "测试引擎",
                    LLMClient.apiErrorDetail(statusCode: 404, body: "<html><body>Not Found</body></html>")
                ))
            }
        }

        viewModel.runTransform(text: "hello", action: .translate)
        try await waitUntil { self.viewModel.errorMessage != nil }

        XCTAssertEqual(viewModel.errorAction, .openEngineSettings)
        XCTAssertTrue(viewModel.errorMessage?.contains("这个模型不存在") == true)
    }

    // MARK: - 语音权限被拒：必须有「去授权」

    func testVoicePermissionErrorOffersGrantAction() {
        var requested = false
        viewModel.onRequestVoicePermission = { requested = true }

        viewModel.voiceError = VoiceInputService.VoiceError.microphoneDenied.localizedDescription
        XCTAssertTrue(viewModel.voiceErrorIsPermission, "权限类语音错误必须能给出「去授权」")

        viewModel.requestVoicePermission()
        XCTAssertTrue(requested, "点「去授权」必须有实际动作")

        // 不是权限问题时不给「去授权」
        viewModel.voiceError = "没听清，再按住说一次"
        XCTAssertFalse(viewModel.voiceErrorIsPermission)
    }

    func testDeniedVoicePermissionTargetsTheRightSettingsPane() {
        XCTAssertEqual(Permissions.voiceGrantTarget(microphone: .denied, speech: .notDetermined), .microphone)
        XCTAssertEqual(Permissions.voiceGrantTarget(microphone: .authorized, speech: .denied), .speechRecognition)
        XCTAssertNil(Permissions.voiceGrantTarget(microphone: .notDetermined, speech: .notDetermined))
    }

    // MARK: - 错误条上的「重试」必须真的重试（空响应 / 异常 / 看门狗，问答与变换都过一遍）

    func testChatEmptyResponseOffersRetryThatActuallyRetriesTheQuestion() async throws {
        let attempts = CallCounter()
        viewModel.chatStreamProvider = { _, _ in
            attempts.fire()
            if attempts.count == 1 {
                // 第一次：空响应（一个字都没吐就结束）
                return AsyncThrowingStream { continuation in continuation.finish() }
            }
            return AsyncThrowingStream { continuation in
                continuation.yield("完整回答")
                continuation.finish()
            }
        }

        viewModel.input = "问题"
        viewModel.send()
        try await waitUntil { self.viewModel.errorAction == .retry && !self.viewModel.isStreaming }

        viewModel.performErrorAction()
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "完整回答" } }

        XCTAssertEqual(attempts.count, 2, "空响应后点「重试」应再发一次请求")
        XCTAssertNil(viewModel.errorAction, "重试成功后错误条消失")
    }

    func testTransformEmptyResponseOffersRetryThatActuallyRetriesTheTranslation() async throws {
        let attempts = CallCounter()
        viewModel.transformStreamProvider = { _, _, _ in
            attempts.fire()
            if attempts.count == 1 {
                return AsyncThrowingStream { continuation in continuation.finish() }
            }
            return AsyncThrowingStream { continuation in
                continuation.yield("重试后的译文")
                continuation.finish()
            }
        }

        viewModel.runTransform(text: "hello", action: .translate)
        try await waitUntil { self.viewModel.errorAction == .retry && !self.viewModel.isStreaming }

        viewModel.performErrorAction()
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "重试后的译文" } }

        XCTAssertEqual(attempts.count, 2, "空响应后点「重试」应重跑这次翻译")
        XCTAssertEqual(viewModel.messages.filter { $0.transformSource != nil }.count, 1)
    }

    func testTransformNetworkFailureRetryActuallyRetriesTheTranslation() async throws {
        let attempts = CallCounter()
        viewModel.transformStreamProvider = { _, _, _ in
            attempts.fire()
            if attempts.count == 1 {
                return AsyncThrowingStream { continuation in
                    continuation.finish(throwing: URLError(.notConnectedToInternet))
                }
            }
            return AsyncThrowingStream { continuation in
                continuation.yield("恢复后的译文")
                continuation.finish()
            }
        }

        viewModel.runTransform(text: "hello", action: .translate)
        try await waitUntil { self.viewModel.errorAction == .retry && !self.viewModel.isStreaming }

        viewModel.performErrorAction()
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "恢复后的译文" } }

        XCTAssertEqual(attempts.count, 2)
    }

    func testChatNetworkFailureRetryActuallyRetriesTheQuestion() async throws {
        let attempts = CallCounter()
        viewModel.chatStreamProvider = { _, _ in
            attempts.fire()
            if attempts.count == 1 {
                return AsyncThrowingStream { continuation in
                    continuation.finish(throwing: URLError(.notConnectedToInternet))
                }
            }
            return AsyncThrowingStream { continuation in
                continuation.yield("恢复回答")
                continuation.finish()
            }
        }

        viewModel.input = "问题"
        viewModel.send()
        try await waitUntil { self.viewModel.errorAction == .retry && !self.viewModel.isStreaming }

        viewModel.performErrorAction()
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "恢复回答" } }

        XCTAssertEqual(attempts.count, 2)
    }

    func testChatWatchdogTimeoutRetryRetriesTheQuestion() async throws {
        viewModel.stallTimeout = 0.1
        let attempts = CallCounter()
        viewModel.chatStreamProvider = { _, _ in
            attempts.fire()
            if attempts.count == 1 {
                return AsyncThrowingStream { continuation in continuation.yield("半截回答") }
            }
            return AsyncThrowingStream { continuation in
                continuation.yield("完整回答")
                continuation.finish()
            }
        }

        viewModel.input = "问题"
        viewModel.send()
        // 看门狗每 5 秒轮询一次
        try await waitUntil({ self.viewModel.errorAction == .retry && !self.viewModel.isStreaming }, timeout: 15)

        viewModel.performErrorAction()
        try await waitUntil { !self.viewModel.isStreaming && self.viewModel.messages.contains { $0.content == "完整回答" } }

        XCTAssertEqual(attempts.count, 2, "看门狗超时后点「重试」要重新发这次提问")
        let answers = viewModel.messages.filter { $0.role == .assistant }
        XCTAssertEqual(answers.count, 1, "不完整的旧回答被新回答替换")
        XCTAssertEqual(answers.first?.incomplete, false)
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
