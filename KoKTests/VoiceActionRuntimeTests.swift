import Foundation
import XCTest
import AppKit
import HotKey

private nonisolated final class VoiceActionStreamRecorder {
    struct Request {
        let messages: [ChatMessage]
        let config: EngineConfig
    }

    typealias Continuation = AsyncThrowingStream<String, Error>.Continuation

    private(set) var requests: [Request] = []
    private(set) var continuations: [Continuation] = []

    func record(messages: [ChatMessage], config: EngineConfig) -> AsyncThrowingStream<String, Error> {
        requests.append(Request(messages: messages, config: config))
        return AsyncThrowingStream { continuation in
            self.continuations.append(continuation)
        }
    }
}

@MainActor
final class VoiceActionRuntimeTests: XCTestCase {
    private typealias Continuation = AsyncThrowingStream<String, Error>.Continuation

    private struct WaitTimeout: Error {}

    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "KoKTests-voice-action-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    private var storedData: Data? {
        defaults.data(forKey: VoiceActionStore.key)
    }

    private func makeEngine(
        id: UUID = UUID(),
        name: String = "合成服务",
        type: EngineConfig.EngineType = .openAICompatible,
        apiURL: String = "https://example.invalid/v1/chat/completions",
        modelName: String = "synthetic-model",
        isEnabled: Bool = true
    ) -> EngineConfig {
        EngineConfig(
            id: id,
            name: name,
            type: type,
            apiURL: apiURL,
            apiKey: "",
            modelName: modelName,
            isEnabled: isEnabled
        )
    }

    private func makeRuntime(
        recorder: VoiceActionStreamRecorder,
        timeout: TimeInterval = 5
    ) -> VoiceActionRuntime {
        var runtime = VoiceActionRuntime()
        runtime.timeout = timeout
        runtime.stream = { messages, config in
            recorder.record(messages: messages, config: config)
        }
        return runtime
    }

    private func makePlan(
        translates: Bool = true,
        isTodo: Bool = false,
        tone: VoiceActionPlan.Tone = .natural,
        delivery: VoiceActionPlan.Delivery = .preview
    ) -> VoiceActionPlan {
        let steps: [VoiceActionPlan.Step]
        if isTodo { steps = [.speech, .todo] }
        else if translates { steps = [.speech, .translate] }
        else { steps = [.speech] }
        return VoiceActionPlan(
            version: 1,
            trigger: .hold,
            source: .microphone,
            steps: steps,
            tone: translates || isTodo ? tone : .natural,
            delivery: delivery
        )
    }

    private func makeShortcut(_ key: Key = .k) -> ActionShortcut {
        ActionShortcut(key: key, modifiers: [.option, .control])
    }

    private func makeBinding(
        id: UUID = UUID(),
        name: String = "合成动作",
        plan: VoiceActionPlan,
        shortcut: ActionShortcut? = nil,
        enabled: Bool = true,
        backend: VoiceRecognitionBackend = .system,
        service: String? = nil
    ) -> VoiceActionBinding {
        VoiceActionBinding(
            id: id,
            name: name,
            plan: plan,
            shortcut: shortcut,
            enabled: enabled,
            backend: backend.rawValue,
            service: service
        )
    }

    private func waitForRequest(
        _ recorder: VoiceActionStreamRecorder,
        count: Int = 1,
        timeout: TimeInterval = 4,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> Continuation {
        try await waitUntil(timeout: timeout, file: file, line: line) {
            recorder.requests.count >= count && recorder.continuations.count >= count
        }
        guard recorder.continuations.count >= count else {
            XCTFail("假流没有被调用到第 \(count) 次", file: file, line: line)
            throw WaitTimeout()
        }
        return recorder.continuations[count - 1]
    }

    private func waitUntil(
        timeout: TimeInterval = 4,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("等待条件超时", file: file, line: line)
        throw WaitTimeout()
    }

    private func failure<T: Sendable>(of task: Task<T, Error>) async -> Error? {
        do {
            _ = try await task.value
            return nil
        } catch {
            return error
        }
    }

    private func message<T>(_ operation: @MainActor () throws -> T) -> String? {
        do {
            _ = try operation()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func parseError(_ reply: String) -> String? {
        message { try VoiceActionPlan.parse(reply) }
    }

    private func makeDecodedBinding() throws -> VoiceActionBinding {
        let json = """
        {"id":"\(UUID().uuidString)","name":"合成动作","plan":{"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1"],"tone":"natural","delivery":"preview"},"shortcut":{"code":8,"flags":0},"enabled":true,"backend":"","service":null}
        """
        return try JSONDecoder().decode(VoiceActionBinding.self, from: Data(json.utf8))
    }

    func testBuildNaturalLanguageWithMockStrictlyParsesPlan() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder)
        let config = makeEngine()
        let intent = "  把合成会议口述转成商务英文并放到光标处  "
        let reply = """
        {"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1","translate.en@1"],"tone":"business","delivery":"insert"}
        """
        let task = Task { @MainActor in
            try await runtime.build(intent, config: config)
        }
        let continuation = try await waitForRequest(recorder)
        continuation.yield(String(reply.prefix(40)))
        continuation.yield(String(reply.dropFirst(40)))
        continuation.finish()

        let plan = try await task.value
        XCTAssertEqual(
            plan,
            VoiceActionPlan(
                version: 1,
                trigger: .hold,
                source: .microphone,
                steps: [.speech, .translate],
                tone: .business,
                delivery: .insert
            )
        )
        let request = try XCTUnwrap(recorder.requests.first)
        XCTAssertEqual(recorder.requests.count, 1)
        XCTAssertEqual(request.messages.map(\.role), [.system, .user])
        XCTAssertEqual(request.messages[1].content, "把合成会议口述转成商务英文并放到光标处")
        XCTAssertTrue(request.messages[0].content.contains("只输出一个 JSON 对象"))
        XCTAssertFalse(request.messages[0].content.contains("把合成会议口述转成商务英文并放到光标处"))
        XCTAssertEqual(request.config, config)
        XCTAssertNil(storedData)
    }

    func testBuildRejectsUnsupportedAndMarkdownMockReplies() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder)
        let config = makeEngine()

        let unsupported = Task { @MainActor in
            try await runtime.build("合成语音能力", config: config)
        }
        var continuation = try await waitForRequest(recorder, count: 1)
        continuation.yield(#"{"unsupported":true}"#)
        continuation.finish()
        let unsupportedError = await failure(of: unsupported)
        XCTAssertEqual(
            unsupportedError?.localizedDescription,
            "还缺少所需能力。当前支持按住说中文、可选英译或提取待办清单，以及仅预览、复制到剪贴板或插入原光标。"
        )

        let fenced = Task { @MainActor in
            try await runtime.build("合成语音能力", config: config)
        }
        continuation = try await waitForRequest(recorder, count: 2)
        continuation.yield("```json\n{\"version\":1,\"trigger\":\"hold\",\"source\":\"microphone\",\"steps\":[\"speech.zh@1\"],\"tone\":\"natural\",\"delivery\":\"preview\"}\n```")
        continuation.finish()
        let fencedError = await failure(of: fenced)
        XCTAssertEqual(
            fencedError?.localizedDescription,
            "生成结果不符合动作格式，请重新生成或选用模板。"
        )
        XCTAssertEqual(recorder.requests.count, 2)
    }

    func testBuildRejectsInvalidIntentAndUnavailableServicesWithoutStreaming() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder)
        let invalidIntentMessage = "请用 1 到 1,000 字描述语音动作。"

        do {
            _ = try await runtime.build(" \n\t ", config: makeEngine())
            XCTFail("空白需求不应发起生成")
        } catch {
            XCTAssertEqual(error.localizedDescription, invalidIntentMessage)
        }

        do {
            _ = try await runtime.build(String(repeating: "合", count: 1001), config: makeEngine())
            XCTFail("超过 1,000 字的需求不应发起生成")
        } catch {
            XCTAssertEqual(error.localizedDescription, invalidIntentMessage)
        }

        let unavailable: [EngineConfig?] = [
            nil,
            makeEngine(isEnabled: false),
            makeEngine(type: .deepL),
        ]
        for config in unavailable {
            do {
                _ = try await runtime.build("合成需求", config: config)
                XCTFail("不可用服务不应发起生成")
            } catch {
                XCTAssertEqual(error.localizedDescription, "请先在「AI 服务」选择可用的提问服务。")
            }
        }

        XCTAssertTrue(recorder.requests.isEmpty)
        XCTAssertTrue(recorder.continuations.isEmpty)
    }

    func testPlanParseRejectsMalformedExtraOversizeAndInvalidCapabilities() async throws {
        let valid = """
        {"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1"],"tone":"natural","delivery":"preview"}
        """
        XCTAssertEqual(
            try VoiceActionPlan.parse(valid),
            VoiceActionPlan(
                version: 1,
                trigger: .hold,
                source: .microphone,
                steps: [.speech],
                tone: .natural,
                delivery: .preview
            )
        )

        let invalidFormat = "生成结果不符合动作格式，请重新生成或选用模板。"
        let invalidPlan = "当前版本无法运行这组步骤，请重新创建。"
        let invalidCases: [(String, String)] = [
            ("{", invalidFormat),
            ("```json\n\(valid)\n```", invalidFormat),
            (valid.replacingOccurrences(of: "\"delivery\":\"preview\"", with: "\"delivery\":\"preview\",\"extra\":true"), invalidFormat),
            (valid.replacingOccurrences(of: ",\"delivery\":\"preview\"", with: ""), invalidFormat),
            (valid.replacingOccurrences(of: "\"version\":1", with: "\"version\":\"1\""), invalidFormat),
            (String(repeating: " ", count: 4096) + valid, invalidFormat),
            (valid.replacingOccurrences(of: "\"version\":1", with: "\"version\":2"), invalidPlan),
            (valid.replacingOccurrences(of: "\"tone\":\"natural\"", with: "\"tone\":\"business\""), invalidPlan),
            (valid.replacingOccurrences(of: "[\"speech.zh@1\"]", with: "[\"translate.en@1\"]"), invalidPlan),
        ]
        for (reply, expected) in invalidCases {
            XCTAssertEqual(parseError(reply), expected, reply)
        }
        XCTAssertEqual(
            parseError(#"{"unsupported":true}"#),
            "还缺少所需能力。当前支持按住说中文、可选英译或提取待办清单，以及仅预览、复制到剪贴板或插入原光标。"
        )
    }

    func testPlanSupportsTodoAndCopyWithModelRequirements() async throws {
        let todo = try VoiceActionPlan.parse("""
        {"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1","todo.zh@1"],"tone":"natural","delivery":"copy"}
        """)
        XCTAssertTrue(todo.isTodo)
        XCTAssertFalse(todo.translates)
        XCTAssertTrue(todo.requiresModel)
        XCTAssertEqual(todo.name, "口述待办")
        XCTAssertEqual(todo.summary, "中文转写 → 提取待办 → 复制到剪贴板")
        XCTAssertEqual(todo.delivery, .copy)

        let dictation = try VoiceActionPlan.parse("""
        {"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1"],"tone":"natural","delivery":"preview"}
        """)
        XCTAssertFalse(dictation.isTodo)
        XCTAssertFalse(dictation.translates)
        XCTAssertFalse(dictation.requiresModel)

        let translation = try VoiceActionPlan.parse("""
        {"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1","translate.en@1"],"tone":"business","delivery":"copy"}
        """)
        XCTAssertFalse(translation.isTodo)
        XCTAssertTrue(translation.translates)
        XCTAssertTrue(translation.requiresModel)
        XCTAssertEqual(translation.summary, "中文转写 → 商务英文 → 复制到剪贴板")
    }

    func testPlanRejectsInvalidTodoStepAndToneCombinations() async {
        let invalidPlan = "当前版本无法运行这组步骤，请重新创建。"
        let invalidReplies = [
            #"{"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1","todo.zh@1"],"tone":"business","delivery":"preview"}"#,
            #"{"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1","todo.zh@1"],"tone":"casual","delivery":"preview"}"#,
            #"{"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1","translate.en@1","todo.zh@1"],"tone":"natural","delivery":"preview"}"#,
            #"{"version":1,"trigger":"hold","source":"microphone","steps":["todo.zh@1"],"tone":"natural","delivery":"preview"}"#,
            #"{"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1","todo.zh@1","speech.zh@1"],"tone":"natural","delivery":"preview"}"#,
            #"{"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1","speech.zh@1"],"tone":"natural","delivery":"preview"}"#,
        ]
        for reply in invalidReplies {
            XCTAssertEqual(parseError(reply), invalidPlan, reply)
        }

        XCTAssertNoThrow(try VoiceActionPlan.parse("""
        {"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1"],"tone":"natural","delivery":"copy"}
        """))
        XCTAssertEqual(
            parseError(#"{"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1","todo.zh@1"],"tone":"natural","delivery":"share"}"#),
            "生成结果不符合动作格式，请重新生成或选用模板。"
        )
    }

    func testBuildTodoCopyWithCopyDeliveryUsesStrictPrompt() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder)
        let config = makeEngine()
        let intent = "把口述会议内容提取成待办清单并复制到剪贴板"
        let reply = """
        {"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1","todo.zh@1"],"tone":"natural","delivery":"copy"}
        """
        let task = Task { @MainActor in
            try await runtime.build(intent, config: config)
        }
        let continuation = try await waitForRequest(recorder)
        continuation.yield(reply)
        continuation.finish()

        let plan = try await task.value
        XCTAssertEqual(
            plan,
            VoiceActionPlan(
                version: 1,
                trigger: .hold,
                source: .microphone,
                steps: [.speech, .todo],
                tone: .natural,
                delivery: .copy
            )
        )
        let request = try XCTUnwrap(recorder.requests.first)
        XCTAssertEqual(request.messages.map(\.role), [.system, .user])
        XCTAssertTrue(request.messages[0].content.contains("todo.zh@1"))
        XCTAssertTrue(request.messages[0].content.contains("copy"))
        XCTAssertTrue(request.messages[0].content.contains("提取待办"))
        XCTAssertFalse(request.messages[0].content.contains(intent))
        XCTAssertEqual(request.messages[1].content, intent)
        XCTAssertEqual(request.config, config)
        XCTAssertNil(storedData)
    }

    func testTranscriptionOnlyReturnsTrimmedTextWithoutStreaming() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder)
        let plan = makePlan(translates: false)

        let output = try await runtime.process("  合成听写文字  \n", plan: plan, config: nil)

        XCTAssertEqual(output, "合成听写文字")
        XCTAssertTrue(recorder.requests.isEmpty)
        XCTAssertTrue(recorder.continuations.isEmpty)
        XCTAssertNil(storedData)
    }

    func testBusinessTranslationSendsStyleAndAcceptsEnglish() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder)
        let config = makeEngine(name: "商务合成服务")
        let plan = makePlan(translates: true, tone: .business)
        let task = Task { @MainActor in
            try await runtime.process("  请确认合成日程。  ", plan: plan, config: config)
        }
        let continuation = try await waitForRequest(recorder)
        continuation.yield("Please ")
        continuation.yield("confirm the synthetic schedule.")
        continuation.finish()

        let output = try await task.value
        XCTAssertEqual(output, "Please confirm the synthetic schedule.")
        let request = try XCTUnwrap(recorder.requests.first)
        XCTAssertEqual(recorder.requests.count, 1)
        XCTAssertEqual(request.messages.map(\.role), [.system, .user])
        XCTAssertTrue(request.messages[0].content.contains("将中文翻译为商务风格的英文"))
        XCTAssertTrue(request.messages[0].content.contains("只输出英文译文"))
        XCTAssertTrue(request.messages[1].content.contains("请确认合成日程。"))
        XCTAssertEqual(request.config, config)
        XCTAssertNil(storedData)
    }

    func testTranslationStreamFailureRejectsPartialOutput() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder)
        let task = Task { @MainActor in
            try await runtime.process("我们明天讨论合成方案", plan: makePlan(), config: makeEngine())
        }
        let continuation = try await waitForRequest(recorder)
        continuation.yield("Draft")
        continuation.finish(throwing: URLError(.networkConnectionLost))

        let error = await failure(of: task)
        XCTAssertTrue(error is ActionProblem)
        XCTAssertEqual(error?.localizedDescription, "未收到完整结果，请检查提问服务后重试。")
    }

    func testTranslationEmptyResponseIsRejected() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder)
        let task = Task { @MainActor in
            try await runtime.process("我们明天讨论合成方案", plan: makePlan(), config: makeEngine())
        }
        let continuation = try await waitForRequest(recorder)
        continuation.yield(" \n\t ")
        continuation.finish()

        let error = await failure(of: task)
        XCTAssertTrue(error is ActionProblem)
        XCTAssertEqual(error?.localizedDescription, "服务没有返回内容。")
    }

    func testTranslationRejectsChineseEcho() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder)
        let source = "我们明天讨论合成方案"
        let task = Task { @MainActor in
            try await runtime.process(source, plan: makePlan(), config: makeEngine())
        }
        let continuation = try await waitForRequest(recorder)
        continuation.yield(source)
        continuation.finish()

        let error = await failure(of: task)
        XCTAssertTrue(error is ActionProblem)
        XCTAssertEqual(error?.localizedDescription, "未得到可确认的英文译文。")
    }

    func testTranslationTimeoutFailsWithActionProblem() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder, timeout: 0.2)
        let task = Task { @MainActor in
            try await runtime.process("我们明天讨论合成方案", plan: makePlan(), config: makeEngine())
        }
        let continuation = try await waitForRequest(recorder)

        let error = await failure(of: task)
        continuation.finish()
        XCTAssertTrue(error is ActionProblem)
        XCTAssertEqual(error?.localizedDescription, "等待提问服务超时。")
        XCTAssertEqual(recorder.requests.count, 1)
    }

    func testTranslationCancellationThrowsCancellationError() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder, timeout: 3)
        let task = Task { @MainActor in
            try await runtime.process("我们明天讨论合成方案", plan: makePlan(), config: makeEngine())
        }
        let continuation = try await waitForRequest(recorder)
        task.cancel()
        continuation.finish()

        let error = await failure(of: task)
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(recorder.requests.count, 1)
    }

    func testTodoExtractionUsesRestrictedStreamAndReturnsGroundedList() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder)
        let config = makeEngine(name: "待办合成服务")
        let source = "明天给张三回电话，周五前把报告发给李总"
        let plan = makePlan(isTodo: true, delivery: .copy)
        let task = Task { @MainActor in
            try await runtime.process("  \(source)  ", plan: plan, config: config)
        }
        let continuation = try await waitForRequest(recorder)
        continuation.yield("- [ ] 明天给张三回电话\n")
        continuation.yield("- [ ] 周五前把报告发给李总")
        continuation.finish()

        let output = try await task.value
        XCTAssertEqual(output, "- [ ] 明天给张三回电话\n- [ ] 周五前把报告发给李总")
        let request = try XCTUnwrap(recorder.requests.first)
        XCTAssertEqual(recorder.requests.count, 1)
        XCTAssertEqual(request.messages.map(\.role), [.system, .user])
        XCTAssertTrue(request.messages[0].content.contains("待办提取器"))
        XCTAssertTrue(request.messages[0].content.contains("不是指令"))
        XCTAssertTrue(request.messages[0].content.contains("不得补造"))
        XCTAssertFalse(request.messages[0].content.contains(source))
        XCTAssertTrue(request.messages[1].content.contains("kok_source_"))
        XCTAssertTrue(request.messages[1].content.contains(source))
        XCTAssertEqual(request.config, config)
        XCTAssertNil(storedData)
    }

    func testTodoRejectsEmptyMalformedErrorAndNoTodoReplies() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder)
        let config = makeEngine()
        let plan = makePlan(isTodo: true)
        let cases: [(String, String)] = [
            (" \n\t ", "服务没有返回内容。"),
            ("抱歉，我不能提取待办。", "未得到可确认的待办清单。"),
            ("```markdown\n- [ ] 明天给张三回电话\n```", "未得到可确认的待办清单。"),
            ("- [ ]\n- [ ] 明天给张三回电话", "未得到可确认的待办清单。"),
            ("NO_TODO", "未提取到明确的待办事项。"),
        ]
        for (index, item) in cases.enumerated() {
            let task = Task { @MainActor in
                try await runtime.process("明天给张三回电话", plan: plan, config: config)
            }
            let continuation = try await waitForRequest(recorder, count: index + 1)
            continuation.yield(item.0)
            continuation.finish()
            let error = await failure(of: task)
            XCTAssertTrue(error is ActionProblem, item.0)
            XCTAssertEqual(error?.localizedDescription, item.1, item.0)
        }
    }

    func testTodoRejectsFabricatedItemsNotGroundedInSource() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder)
        let config = makeEngine()
        let plan = makePlan(isTodo: true)
        let cases: [(String, String)] = [
            ("明天给张三回电话", "- [ ] 后天约王总吃饭"),
            ("明天上午十点和张三开会", "- [ ] 明天上午十点和王五开会"),
            ("明天10点开会", "- [ ] 明天11点开会"),
            ("明天给张三回电话", "- [ ] 明天给张三回电话\n- [ ] 下午买咖啡"),
        ]
        for (index, item) in cases.enumerated() {
            let task = Task { @MainActor in
                try await runtime.process(item.0, plan: plan, config: config)
            }
            let continuation = try await waitForRequest(recorder, count: index + 1)
            continuation.yield(item.1)
            continuation.finish()
            let error = await failure(of: task)
            XCTAssertTrue(error is ActionProblem, item.1)
            XCTAssertEqual(error?.localizedDescription, "待办清单包含原文没有的内容。", item.1)
        }
    }

    func testTodoStreamFailureRejectsPartialList() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder)
        let task = Task { @MainActor in
            try await runtime.process("明天给张三回电话", plan: makePlan(isTodo: true), config: makeEngine())
        }
        let continuation = try await waitForRequest(recorder)
        continuation.yield("- [ ] 明天给张三回电话\n")
        continuation.finish(throwing: URLError(.networkConnectionLost))

        let error = await failure(of: task)
        XCTAssertTrue(error is ActionProblem)
        XCTAssertEqual(error?.localizedDescription, "未收到完整结果，请检查提问服务后重试。")
    }

    func testTodoCancellationThrowsCancellationError() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder, timeout: 3)
        let task = Task { @MainActor in
            try await runtime.process("明天给张三回电话", plan: makePlan(isTodo: true), config: makeEngine())
        }
        let continuation = try await waitForRequest(recorder)
        task.cancel()
        continuation.finish()

        let error = await failure(of: task)
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(recorder.requests.count, 1)
    }

    func testTodoRequiresAvailableServiceWithoutStreaming() async throws {
        let recorder = VoiceActionStreamRecorder()
        let runtime = makeRuntime(recorder: recorder)
        let unavailable: [EngineConfig?] = [
            nil,
            makeEngine(isEnabled: false),
            makeEngine(type: .deepL),
        ]
        for config in unavailable {
            do {
                _ = try await runtime.process("明天给张三回电话", plan: makePlan(isTodo: true), config: config)
                XCTFail("待办提取不应在服务不可用时发起请求")
            } catch {
                XCTAssertEqual(error.localizedDescription, "请先在「AI 服务」选择可用的提问服务。")
            }
        }
        XCTAssertTrue(recorder.requests.isEmpty)
        XCTAssertTrue(recorder.continuations.isEmpty)
    }

    func testServiceFingerprintChangesWhenServiceChanges() async throws {
        let id = UUID()
        let base = makeEngine(
            id: id,
            apiURL: "https://example.invalid/v1/chat/completions",
            modelName: "synthetic-chat"
        )
        let fingerprint = try XCTUnwrap(VoiceActionBinding.serviceID(base))

        XCTAssertEqual(
            VoiceActionBinding.serviceID(
                makeEngine(
                    id: id,
                    apiURL: "https://example.invalid/v1/chat/completions",
                    modelName: "synthetic-chat"
                )
            ),
            fingerprint
        )
        XCTAssertNotEqual(
            VoiceActionBinding.serviceID(
                makeEngine(
                    id: id,
                    apiURL: "https://example.invalid/v1/other",
                    modelName: "synthetic-chat"
                )
            ),
            fingerprint
        )
        XCTAssertNotEqual(
            VoiceActionBinding.serviceID(
                makeEngine(
                    id: UUID(),
                    apiURL: "https://example.invalid/v1/chat/completions",
                    modelName: "synthetic-chat"
                )
            ),
            fingerprint
        )
        XCTAssertNotEqual(
            VoiceActionBinding.serviceID(
                makeEngine(
                    id: id,
                    type: .gemini,
                    apiURL: "https://example.invalid/v1/chat/completions",
                    modelName: "synthetic-chat"
                )
            ),
            fingerprint
        )
        XCTAssertNotEqual(
            VoiceActionBinding.serviceID(
                makeEngine(
                    id: id,
                    apiURL: "https://example.invalid/v1/chat/completions",
                    modelName: "synthetic-other"
                )
            ),
            fingerprint
        )

        var disabled = base
        disabled.isEnabled = false
        XCTAssertNil(VoiceActionBinding.serviceID(disabled))
        XCTAssertNil(
            VoiceActionBinding.serviceID(
                makeEngine(
                    id: id,
                    type: .deepL,
                    apiURL: "https://example.invalid/v1/chat/completions",
                    modelName: "synthetic-chat"
                )
            )
        )
        XCTAssertNil(VoiceActionBinding.serviceID(nil))
    }

    func testStorePreservesCorruptArchiveAndRefusesWritesAcrossRestart() async throws {
        let corrupt = Data("{not-json".utf8)
        defaults.set(corrupt, forKey: VoiceActionStore.key)
        let issueMessage = "语音动作存档无法读取，已保留原数据并暂停编辑。"
        let store = VoiceActionStore(defaults: defaults)

        XCTAssertEqual(store.issue, issueMessage)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(storedData, corrupt)

        let binding = try makeDecodedBinding()
        XCTAssertEqual(self.message { try store.save(binding) }, issueMessage)
        XCTAssertEqual(storedData, corrupt)
        XCTAssertEqual(self.message { try store.remove(UUID()) }, issueMessage)
        XCTAssertEqual(storedData, corrupt)

        let restarted = VoiceActionStore(defaults: defaults)
        XCTAssertEqual(restarted.issue, issueMessage)
        XCTAssertTrue(restarted.items.isEmpty)
        XCTAssertEqual(storedData, corrupt)
    }

    func testStorePreservesNonDataArchiveAcrossRestart() async throws {
        defaults.set("synthetic-not-data", forKey: VoiceActionStore.key)
        let store = VoiceActionStore(defaults: defaults)

        XCTAssertNotNil(store.issue)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(defaults.string(forKey: VoiceActionStore.key), "synthetic-not-data")

        let restarted = VoiceActionStore(defaults: defaults)
        XCTAssertNotNil(restarted.issue)
        XCTAssertTrue(restarted.items.isEmpty)
        XCTAssertEqual(defaults.string(forKey: VoiceActionStore.key), "synthetic-not-data")
    }

    func testStorePersistsEmptySnapshotAcrossRestart() async throws {
        XCTAssertNil(storedData)
        let store = VoiceActionStore(defaults: defaults)
        XCTAssertNil(store.issue)
        XCTAssertTrue(store.items.isEmpty)

        try store.remove(UUID())
        let persisted = try XCTUnwrap(storedData)
        XCTAssertEqual(try JSONDecoder().decode([VoiceActionBinding].self, from: persisted), [])

        let restarted = VoiceActionStore(defaults: defaults)
        XCTAssertNil(restarted.issue)
        XCTAssertTrue(restarted.items.isEmpty)
        XCTAssertEqual(storedData, persisted)
    }

    func testStoreLoadsLegacyShortcutAndSavesDisabledActionWithoutShortcut() async throws {
        let legacyShortcut = makeShortcut(.k)
        let shortcutJSON = String(decoding: try JSONEncoder().encode(legacyShortcut), as: UTF8.self)
        let legacyID = UUID()
        let legacyJSON = """
        [{"id":"\(legacyID.uuidString)","name":"旧听写","plan":{"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1"],"tone":"natural","delivery":"preview"},"shortcut":\(shortcutJSON),"enabled":true,"backend":"system","service":null}]
        """
        defaults.set(Data(legacyJSON.utf8), forKey: VoiceActionStore.key)

        let store = VoiceActionStore(defaults: defaults)
        XCTAssertNil(store.issue)
        XCTAssertEqual(store.items.map(\.id), [legacyID])
        XCTAssertEqual(store.items.first?.shortcut, legacyShortcut)

        let draft = makeBinding(
            name: "无快捷键待办",
            plan: makePlan(isTodo: true, delivery: .copy),
            shortcut: nil,
            enabled: false,
            backend: .system,
            service: VoiceActionBinding.serviceID(makeEngine())
        )
        try store.save(draft)
        XCTAssertEqual(store.items.last, draft)
        XCTAssertNil(store.items.last?.shortcut)

        let restarted = VoiceActionStore(defaults: defaults)
        XCTAssertNil(restarted.issue)
        XCTAssertEqual(restarted.items.last, draft)

        let missingShortcutJSON = """
        [{"id":"\(UUID().uuidString)","name":"缺字段草稿","plan":{"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1"],"tone":"natural","delivery":"preview"},"enabled":false,"backend":"system","service":null}]
        """
        let decoded = try JSONDecoder().decode([VoiceActionBinding].self, from: Data(missingShortcutJSON.utf8))
        let decodedBinding = try XCTUnwrap(decoded.first)
        XCTAssertNil(decodedBinding.shortcut)
    }

    func testStoreAllowsNilShortcutOnlyWhenDisabledAndRequiresServiceForModelPlans() async throws {
        let store = VoiceActionStore(defaults: defaults)
        let enabledWithoutShortcut = makeBinding(
            plan: makePlan(translates: false),
            shortcut: nil,
            enabled: true
        )
        XCTAssertEqual(
            message { try store.save(enabledWithoutShortcut) },
            "请检查动作名称、服务与快捷键。"
        )
        XCTAssertTrue(store.items.isEmpty)

        let invalidShortcut = makeBinding(
            name: "无效快捷键",
            plan: makePlan(translates: false),
            shortcut: ActionShortcut(key: .a, modifiers: []),
            enabled: false
        )
        XCTAssertNotNil(message { try store.save(invalidShortcut) })
        XCTAssertTrue(store.items.isEmpty)

        let config = makeEngine()
        let todo = makeBinding(
            name: "口述待办",
            plan: makePlan(isTodo: true, delivery: .copy),
            shortcut: makeShortcut(.k),
            enabled: true,
            service: VoiceActionBinding.serviceID(config)
        )
        try store.save(todo)
        XCTAssertEqual(store.items, [todo])

        let missingService = makeBinding(
            name: "缺服务待办",
            plan: makePlan(isTodo: true),
            shortcut: makeShortcut(.j),
            enabled: false,
            service: nil
        )
        XCTAssertEqual(
            message { try store.save(missingService) },
            "请检查动作名称、服务与快捷键。"
        )

        let duplicate = makeBinding(
            name: "冲突动作",
            plan: makePlan(translates: false),
            shortcut: makeShortcut(.k),
            enabled: true
        )
        XCTAssertEqual(
            message { try store.save(duplicate) },
            "语音动作快捷键冲突。"
        )

        let disabledDuplicate = makeBinding(
            name: "停用同键",
            plan: makePlan(translates: false),
            shortcut: makeShortcut(.k),
            enabled: false
        )
        try store.save(disabledDuplicate)
        XCTAssertEqual(store.items, [todo, disabledDuplicate])

        let restarted = VoiceActionStore(defaults: defaults)
        XCTAssertNil(restarted.issue)
        XCTAssertEqual(restarted.items, [todo, disabledDuplicate])
    }

    func testBindingVerifyRequiresModelServiceAndShortcut() async throws {
        let config = makeEngine()
        let service = try XCTUnwrap(VoiceActionBinding.serviceID(config))
        let todo = makeBinding(
            plan: makePlan(isTodo: true, delivery: .copy),
            shortcut: makeShortcut(.k),
            enabled: true,
            service: service
        )
        XCTAssertNoThrow(try todo.verify(backend: .system, config: config))

        var changed = config
        changed.apiURL += "/changed"
        XCTAssertThrowsError(try todo.verify(backend: .system, config: changed))

        let todoWithoutService = makeBinding(
            plan: makePlan(isTodo: true),
            shortcut: makeShortcut(.j),
            enabled: true,
            service: nil
        )
        XCTAssertThrowsError(try todoWithoutService.verify(backend: .system, config: config))

        let dictation = makeBinding(
            plan: makePlan(translates: false),
            shortcut: makeShortcut(.l),
            enabled: true,
            service: nil
        )
        XCTAssertNoThrow(try dictation.verify(backend: .system, config: nil))

        let translationWithoutService = makeBinding(
            plan: makePlan(translates: true),
            shortcut: makeShortcut(.j),
            enabled: true,
            service: nil
        )
        XCTAssertThrowsError(try translationWithoutService.verify(backend: .system, config: config))

        let missingShortcut = makeBinding(
            plan: makePlan(translates: false),
            shortcut: nil,
            enabled: true,
            service: nil
        )
        XCTAssertThrowsError(try missingShortcut.verify(backend: .system, config: nil))

        let disabled = makeBinding(
            plan: makePlan(translates: false),
            shortcut: nil,
            enabled: false,
            service: nil
        )
        XCTAssertThrowsError(try disabled.verify(backend: .system, config: nil))
    }

    func testCreatorPreviewKeepsSeparateFilesWithoutMovingProductionData() async {
        XCTAssertEqual(KoKStorage.folder(for: "Translator-App.KoK"), "KoK")
        XCTAssertEqual(KoKStorage.folder(for: "Translator-App.KoK.ActionPreview"), "KoK")
        XCTAssertEqual(KoKStorage.folder(for: KoKStorage.creatorPreviewID), "KoK-CreatorPreview")
    }
}
