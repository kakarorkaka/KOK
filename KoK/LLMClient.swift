//
//  LLMClient.swift
//  KoK
//
//  大模型请求客户端，翻译与对话共用：
//  - 翻译 = [system: 提示词, user: 原文]
//  - 对话 = 多轮消息
//  支持 OpenAI 兼容协议与 Gemini 的 SSE 流式返回；服务端不支持流式时自动降级为一次性返回。
//

import Foundation
import AppKit

// MARK: - 消息

/// 消息里的一段内容。模型看不到"字符串"，只看得到有序片段：
/// 纯文字是一个 text，图片是一个 image。
enum MessagePart: Equatable {
    case text(String)
    case image(ImageAttachment)
    /// 模型生成的图片（本地全尺寸文件）。只用于展示，永远不会发给模型。
    case generatedImage(GeneratedImage)
}

/// 一条消息。翻译也复用它：system 放提示词，user 放原文。
struct ChatMessage: Identifiable, Equatable {
    enum Role: String, Codable {
        case system
        case user
        case assistant
    }
    
    /// 变换卡片的收尾状态。nil = 正常完成（或根本不是变换卡片）。
    ///
    /// 区分这几种状态不是为了好看：失败卡片上只有一句错误说明，
    /// 中止 / 未完成的卡片上只有半截译文——把它们「替换回原文」会破坏用户的内容。
    enum TransformState: String, Codable {
        /// 一个字都没拿到，卡片上只有一句失败说明
        case failed
        /// 用户手动停止：保留已经流出的半截
        case aborted
        /// 流式中途断开：内容不完整
        case truncated
        /// 存档时这次请求还在跑（退出 / 强退 / 崩溃）：
        /// 没有任何人告诉过用户它被截断了，所以恢复出来既不能替换也不能复制
        case interrupted
        
        var title: String {
            switch self {
            case .failed: return "处理失败 · 不能替换或复制"
            case .aborted: return "已中止 · 内容不完整"
            case .truncated, .interrupted: return "未完成 · 内容不完整"
            }
        }
    }
    
    let id: UUID
    var role: Role
    var parts: [MessagePart]
    
    /// 不渲染在时间线里（「变换卡片」的原文——它已经显示在卡片里了）
    var hidden: Bool = false
    /// 仅本机本轮使用。指令整理规则随重试生效，不写入用户正文。
    var isVoiceCommand = false
    /// 非空表示这是一张「变换卡片」：原文在上、结果在下，带复制 / 替换
    var transformSource: String?
    /// 变换用的动作（ChatAction 的 rawValue），决定卡片上显示什么操作
    var transformActionId: String?
    /// 卡片是怎么收尾的；nil 表示完整完成
    var transformState: TransformState?
    /// 这条回答不完整（流式中途退出 / 中断）。
    /// 独立于 transformState：transformState 只描述变换卡片，普通问答回答没有它。
    var incomplete: Bool = false

    /// 这条回答可以写回哪个 App（写回 = 插到那个 App 的光标处）。
    ///
    /// 仅当本轮确认可编辑且光标没有选区时有值。
    typealias ReplyTarget = WriteBackTarget
    var replyTarget: ReplyTarget?
    /// 与卡片一一绑定。会话恢复时不重建写回凭据。
    var replacementTarget: WriteBackTarget?
    
    var transformAction: ChatAction? {
        transformActionId.flatMap { ChatAction(rawValue: $0) }
    }
    
    /// 能不能把结果替换回原文：只有完整完成的卡片才可以。
    var canReplaceSource: Bool {
        guard let transformSource, let replacementTarget else { return false }
        return transformState == nil && canCopyContent && !replacementTarget.app.isTerminated
            && replacementTarget.matches(source: transformSource)
    }
    
    /// 能不能复制：失败卡片上只有一句错误说明，复制它没有意义；
    /// 「存档时还在跑」的卡片、不完整的回答都没人告诉过用户它被截断，复制出来容易被当成完整内容。
    var canCopyContent: Bool {
        transformState != .failed
            && transformState != .interrupted
            && !incomplete
            && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 能不能把这条回答写回来源 App：必须有落点，而且内容是完整可用的。
    var canApplyReply: Bool {
        replyTarget?.isCaret == true && replyTarget?.app.isTerminated == false && canCopyContent
    }
    
    /// 纯文字部分拼起来（UI 展示、历史记录、提示词都读它）
    var content: String {
        parts.compactMap { part in
            if case .text(let text) = part { return text }
            return nil
        }.joined()
    }
    
    /// 有没有「输入」图片（发给模型的参考图）
    var hasImage: Bool {
        parts.contains { part in
            if case .image = part { return true }
            return false
        }
    }
    
    /// 有没有「生成结果」图片（模型返回的图）
    var hasGeneratedImage: Bool {
        parts.contains { part in
            if case .generatedImage = part { return true }
            return false
        }
    }
    
    init(
        id: UUID = UUID(),
        role: Role,
        parts: [MessagePart],
        hidden: Bool = false,
        transformSource: String? = nil,
        transformActionId: String? = nil,
        transformState: TransformState? = nil,
        incomplete: Bool = false,
        replyTarget: ReplyTarget? = nil
    ) {
        self.id = id
        self.role = role
        self.parts = parts
        self.hidden = hidden
        self.transformSource = transformSource
        self.transformActionId = transformActionId
        self.transformState = transformState
        self.incomplete = incomplete
        self.replyTarget = replyTarget
    }
    
    /// 纯文本便捷构造（翻译、连通性测试、系统提示词都走这里）
    init(id: UUID = UUID(), role: Role, content: String) {
        self.init(id: id, role: role, parts: [.text(content)])
    }
    
    /// 流式追加：接着最后一段文字往后拼
    mutating func appendText(_ chunk: String) {
        if case .text(let existing)? = parts.last {
            parts[parts.count - 1] = .text(existing + chunk)
        } else {
            parts.append(.text(chunk))
        }
    }
}

// MARK: - 用量

/// provider 返回的 token 用量。字段缺失时保持 nil，不用猜测数字。
struct LLMUsage: Equatable {
    let inputTokens: Int
    let outputTokens: Int
    let cachedInputTokens: Int?
    let reasoningTokens: Int?

    var totalTokens: Int { inputTokens + outputTokens }
}

struct LLMCompletion {
    let text: String
    let usage: LLMUsage?
}

// MARK: - 客户端

/// 换池时停止接收新任务，但允许旧池上其他请求自然结束。
nonisolated final class ModelSessionPool {
    private let lock = NSLock()
    private let make: () -> URLSession
    private var active: URLSession

    init(make: @escaping () -> URLSession) {
        self.make = make
        active = make()
    }

    var current: URLSession { lock.withLock { active } }

    func rotate() {
        let next = make()
        let prior = lock.withLock {
            let previous = active
            active = next
            return previous
        }
        prior.finishTasksAndInvalidate()
    }
}

final class LLMClient {
    // 实例没有需要在主线程释放的资源。避免 Swift 6.3 在同步上下文中
    // 为隐式 isolated deinit 调用 swift_task_deinitOnExecutor 导致释放崩溃。
    nonisolated deinit {}

    /// 专用会话，给请求加上明确的超时。
    ///
    /// 之前用 `URLSession.shared`（默认 `timeoutIntervalForRequest = 60`）：
    /// 机器睡一觉醒来后 socket 其实已经死了、URLSession 却未必察觉，
    /// 请求会一直挂着——面板永远停在「Thinking…」、`isStreaming` 一直是 true，
    /// 发送按钮就再也点不动了。这里显式设超时兜底（App 侧另有看门狗）。
    /// 全局共用一条会话：所有请求共享同一个连接池，
    /// 重置时才能一次把死连接清干净（看门狗中止后必须这样做，
    /// 否则下一次请求还会复用那条已经死掉的连接，永远「不返回结果」）。
    private static let pool = ModelSessionPool(make: LLMClient.makeSession)
    private static let polishPool = ModelSessionPool(make: VoicePolishRoute.makeSession)

    #if DEBUG
    /// 合成响应的端到端测试专用；发布版始终使用原连接池。
    var testTransport: URLSession?
    #endif
    private var session: URLSession {
        #if DEBUG
        if let testTransport { return testTransport }
        #endif
        return Self.pool.current
    }
    
    nonisolated private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.default
        // 等「下一份数据」的上限：流式输出期间每来一段就重新计时。
        // 正常首字节 <1s，45 秒一个字节都没有基本可以断定这条连接已经死了。
        config.timeoutIntervalForRequest = 45
        // 整个请求的上限：留足长回答的余量
        config.timeoutIntervalForResource = 600
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }
    
    /// 丢掉当前连接池、换一条全新会话。
    ///
    /// 进程长期运行（几天）+ 睡眠 / 换网之后，keep-alive 池里可能全是死连接，
    /// URLSession 却仍然优先复用它们 —— 请求会挂在复用上一直没响应，
    /// 表现就是「点了没结果」，最后被 App 的看门狗砍掉。
    private func resetSession() {
        Self.resetConnections()
    }
    
    /// 看门狗只取消自己的业务 Task，其他请求可以继续使用旧池。
    static func resetConnections() {
        pool.rotate()
    }
    
    /// 只重试建连阶段的失败。超时和响应中断时，上游可能已经计费。
    static func isStaleConnectionError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }
    
    /// 只有服务明确拒绝流式协议时才改成非流式，不重放认证、额度、过载等错误。
    static func streamUnsupported(_ error: Error) -> Bool {
        guard case .apiError(_, let detail) = error as? ServiceError else { return false }
        let lower = detail.lowercased()
        guard lower.hasPrefix("http 400:") || lower.hasPrefix("http 422:") else { return false }
        return lower.contains("stream") && ["not supported", "unsupported", "does not support", "不支持", "must be false"].contains { lower.contains($0) }
    }

    func stream(
        messages: [ChatMessage],
        using config: EngineConfig,
        strict: Bool = false
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await ServiceRequest.tracked(using: config) {
                        var started = false
                        var prefix = ""
                        let emit: (String) -> Void = { chunk in
                            if started {
                                continuation.yield(chunk)
                            } else if chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                prefix = String((prefix + chunk).suffix(4096))
                            } else {
                                started = true
                                continuation.yield(prefix + chunk)
                            }
                        }
                        do {
                            try await self.performStream(
                                messages: messages, config: config, strict: strict, onChunk: emit
                            )
                        } catch {
                            try Task.checkCancellation()
                            guard !started else { throw error }
                            if Self.streamUnsupported(error) {
                                let completion = try await self.requestCompletion(
                                    messages: messages, using: config, strict: strict
                                )
                                emit(completion.text)
                            } else if Self.isStaleConnectionError(error) {
                                self.resetSession()
                                try await self.performStream(
                                    messages: messages, config: config, strict: strict, onChunk: emit
                                )
                            } else {
                                throw error
                            }
                        }
                        guard started else { throw ServiceError.emptyResponse(config.name) }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    if strict { continuation.finish(throwing: CancellationError()) }
                    else { continuation.finish() }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 自定义动作的独立入口：正文仍按原来的流式方式交付，但必须收到明确的正常结束信号。
    ///
    /// 普通对话/翻译继续使用默认的 `stream` 行为，避免兼容服务漏发结束标记时突然失败。
    /// 模型输出始终只是数据，这里只校验传输完整性，不解释或执行其中的任何指令。
    func actionStream(
        messages: [ChatMessage],
        using config: EngineConfig
    ) -> AsyncThrowingStream<String, Error> {
        stream(messages: messages, using: config, strict: true)
    }
    
    /// 非流式请求（降级路径，也用于连通性测试）
    func complete(messages: [ChatMessage], using config: EngineConfig) async throws -> String {
        try await completeWithUsage(messages: messages, using: config).text
    }

    /// 语音整理用：保留 provider 返回的 usage，便于本地核算 token 成本。
    /// `disableThinking` 只对内置与 DeepSeek 官方接口生效；其他 provider 不会被塞不认识字段。
    func completeWithUsage(
        messages: [ChatMessage],
        using config: EngineConfig,
        disableThinking: Bool = false,
        temperature: Double? = nil,
        topP: Double? = nil,
        forVoicePolish: Bool = false
    ) async throws -> LLMCompletion {
        try await ServiceRequest.tracked(using: config) {
            try await self.requestCompletion(messages: messages, using: config, disableThinking: disableThinking,
                                             temperature: temperature, topP: topP, forVoicePolish: forVoicePolish)
        }
    }

    private func requestCompletion(
        messages: [ChatMessage], using config: EngineConfig,
        disableThinking: Bool = false, temperature: Double? = nil, topP: Double? = nil,
        strict: Bool = false, forVoicePolish: Bool = false
    ) async throws -> LLMCompletion {
        let apiKey = config.resolvedAPIKey
        guard !apiKey.isEmpty else { throw ServiceError.missingAPIKey(config.name) }
        
        switch config.type {
        case .openAICompatible:
            let request = try makeOpenAIRequest(
                config: config,
                apiKey: apiKey,
                messages: messages,
                stream: false,
                disableThinking: disableThinking && Self.isDeepSeekAPI(config),
                temperature: temperature,
                topP: topP
            )
            let direct = forVoicePolish && VoicePolishRoute.isDirect(config: config)
            let data = try await send(request, engine: config.name, directPolish: direct)
            if strict {
                return LLMCompletion(text: try Self.actionCompletionText(data, type: .openAICompatible, engine: config.name), usage: nil)
            }
            return try parseOpenAI(data, engine: config.name, forVoicePolish: forVoicePolish)
            
        case .gemini:
            let request = try makeGeminiRequest(
                config: config,
                apiKey: apiKey,
                messages: messages,
                stream: false,
                temperature: temperature,
                topP: topP
            )
            let data = try await send(request, engine: config.name)
            if strict {
                return LLMCompletion(text: try Self.actionCompletionText(data, type: .gemini, engine: config.name), usage: nil)
            }
            return try parseGemini(data, engine: config.name, forVoicePolish: forVoicePolish)
            
        case .deepL:
            throw ServiceError.unsupportedEngine(config.name)
        }
    }

    private static func isDeepSeekAPI(_ config: EngineConfig) -> Bool {
        guard config.type == .openAICompatible else { return false }
        // 内置服务本身也是转给 DeepSeek；「关闭思考」对语音整理同样生效。
        return config.id == KOKBuiltinService.modelID
            || config.apiURL.lowercased().contains("api.deepseek.com")
    }
    
    // MARK: - 流式实现
    
    private func performStream(
        messages: [ChatMessage],
        config: EngineConfig,
        strict: Bool = false,
        onChunk: (String) -> Void
    ) async throws {
        let apiKey = config.resolvedAPIKey
        guard !apiKey.isEmpty else { throw ServiceError.missingAPIKey(config.name) }
        
        let request: URLRequest
        switch config.type {
        case .openAICompatible:
            request = try makeOpenAIRequest(config: config, apiKey: apiKey, messages: messages, stream: true)
        case .gemini:
            request = try makeGeminiRequest(config: config, apiKey: apiKey, messages: messages, stream: true)
        case .deepL:
            throw ServiceError.unsupportedEngine(config.name)
        }
        
        let (bytes, response) = try await session.bytes(for: request)
        
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            var detail = ""
            for try await line in bytes.lines {
                detail += line
                if detail.utf8.count >= 2048 { break }
            }
            throw ServiceError.apiError(config.name, Self.apiErrorDetail(statusCode: http.statusCode, body: detail))
        }

        // 部分兼容服务忽略 stream 并直接返回完整 JSON。复用该响应，不重复发送。
        if response.mimeType == "application/json" {
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            try Self.checkResponseBody(data, engine: config.name)
            if strict {
                onChunk(try Self.actionCompletionText(data, type: config.type, engine: config.name))
                return
            }
            switch config.type {
            case .openAICompatible: onChunk(try parseOpenAI(data, engine: config.name).text)
            case .gemini: onChunk(try parseGemini(data, engine: config.name).text)
            case .deepL: throw ServiceError.unsupportedEngine(config.name)
            }
            return
        }

        if strict {
            var validator = ActionStreamValidator(type: config.type, engine: config.name)
            for try await line in bytes.lines {
                try Task.checkCancellation()

                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
                if payload.isEmpty { continue }

                switch try validator.consume(payload) {
                case .ignored:
                    break
                case .text(let text):
                    onChunk(text)
                case .done:
                    try Task.checkCancellation()
                    try validator.finish()
                    return
                }
            }
            try Task.checkCancellation()
            try validator.finish()
            return
        }
        
        for try await line in bytes.lines {
            try Task.checkCancellation()
            
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
            if payload.isEmpty { continue }
            if payload == "[DONE]" { break }
            
            if let text = try Self.streamText(payload, type: config.type, engine: config.name) {
                onChunk(text)
            }
        }
    }

    // MARK: - 自定义动作的完整性校验

    private struct ActionTextPart: Decodable {
        let text: String?
        let thought: Bool?
        var answer: String { thought == true ? "" : (text ?? "") }
    }

    /// 严格模式只认 provider 的明确结束标记：
    /// OpenAI 兼容：`finish_reason == "stop"` 或 `[DONE]`；Gemini：`finishReason == "STOP"`。
    /// 截断、安全过滤、连接提前结束和结构畸形都抛错，且错误详情只带固定分类码，不回显响应。
    struct ActionStreamValidator {
        enum Event: Equatable {
            case ignored
            case text(String)
            case done
        }

        private struct OpenAIChunk: Decodable {
            struct Choice: Decodable {
                struct Delta: Decodable { let content: String? }
                let index: Int?
                let delta: Delta?
                let finish_reason: String?
            }
            let choices: [Choice]
        }

        private struct GeminiChunk: Decodable {
            struct Candidate: Decodable {
                struct Content: Decodable {
                    let parts: [ActionTextPart]?
                }
                let index: Int?
                let content: Content?
                let finishReason: String?
            }
            struct PromptFeedback: Decodable { let blockReason: String? }
            struct UsageMetadata: Decodable { let promptTokenCount: Int? }
            let candidates: [Candidate]?
            let promptFeedback: PromptFeedback?
            let usageMetadata: UsageMetadata?
        }

        private let type: EngineConfig.EngineType
        private let engine: String
        private var seenChoices: Set<Int> = []
        private var stoppedChoices: Set<Int> = []
        private var sawDone = false

        init(type: EngineConfig.EngineType, engine: String) {
            self.type = type
            self.engine = engine
        }

        /// 消费一条 SSE 的 data 负载。只有 `.text` 交给调用方，`.done` 是 OpenAI 的终止帧。
        mutating func consume(_ payload: String) throws -> Event {
            guard type != .deepL else { throw ServiceError.unsupportedEngine(engine) }
            if payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .ignored }

            if payload == "[DONE]" {
                guard type == .openAICompatible else {
                    throw LLMClient.actionStreamMalformed(engine)
                }
                sawDone = true
                return .done
            }

            let data = Data(payload.utf8)
            try LLMClient.checkResponseBody(data, engine: engine)
            do {
                switch type {
                case .openAICompatible:
                    return try consumeOpenAI(payload)
                case .gemini:
                    return try consumeGemini(payload)
                case .deepL:
                    throw ServiceError.unsupportedEngine(engine)
                }
            } catch let error as ServiceError {
                throw error
            } catch {
                throw LLMClient.actionStreamMalformed(engine)
            }
        }

        /// 网络流结束时调用：没有明确正常结束标记就按中断处理。
        mutating func finish() throws {
            guard type != .deepL else { throw ServiceError.unsupportedEngine(engine) }
            switch type {
            case .openAICompatible:
                guard sawDone || (!seenChoices.isEmpty && seenChoices.isSubset(of: stoppedChoices)) else {
                    throw LLMClient.actionStreamIncomplete(engine)
                }
            case .gemini:
                guard !seenChoices.isEmpty, seenChoices.isSubset(of: stoppedChoices) else {
                    throw LLMClient.actionStreamIncomplete(engine)
                }
            case .deepL:
                throw ServiceError.unsupportedEngine(engine)
            }
        }

        private mutating func consumeOpenAI(_ payload: String) throws -> Event {
            let chunk: OpenAIChunk
            do {
                chunk = try JSONDecoder().decode(OpenAIChunk.self, from: Data(payload.utf8))
            } catch {
                throw LLMClient.actionStreamMalformed(engine)
            }

            var text: String?
            for (position, choice) in chunk.choices.enumerated() {
                guard choice.delta != nil || choice.finish_reason != nil else {
                    throw LLMClient.actionStreamMalformed(engine)
                }
                let key = choice.index ?? position
                seenChoices.insert(key)
                if let reason = choice.finish_reason {
                    try LLMClient.validateOpenAIFinishReason(reason, engine: engine)
                    stoppedChoices.insert(key)
                }
                if key == 0, let content = choice.delta?.content, !content.isEmpty {
                    text = content
                }
            }
            if let text { return .text(text) }
            return .ignored
        }

        private mutating func consumeGemini(_ payload: String) throws -> Event {
            let chunk: GeminiChunk
            do {
                chunk = try JSONDecoder().decode(GeminiChunk.self, from: Data(payload.utf8))
            } catch {
                throw LLMClient.actionStreamMalformed(engine)
            }

            if let block = chunk.promptFeedback?.blockReason, !block.isEmpty {
                throw LLMClient.actionStreamFiltered(engine)
            }
            if chunk.candidates == nil, chunk.promptFeedback == nil, chunk.usageMetadata == nil {
                throw LLMClient.actionStreamMalformed(engine)
            }
            guard let candidates = chunk.candidates else { return .ignored }

            var text: String?
            for (position, candidate) in candidates.enumerated() {
                guard candidate.content != nil || candidate.finishReason != nil else {
                    throw LLMClient.actionStreamMalformed(engine)
                }
                let key = candidate.index ?? position
                seenChoices.insert(key)
                if let reason = candidate.finishReason {
                    try LLMClient.validateGeminiFinishReason(reason, engine: engine)
                    stoppedChoices.insert(key)
                }
                if key == 0,
                   let content = candidate.content?.parts?.map(\.answer).joined(), !content.isEmpty {
                    text = content
                }
            }
            if let text { return .text(text) }
            return .ignored
        }
    }

    /// 完整 JSON（忽略 stream 的兼容服务，或服务明确拒绝流式后的非流式降级）也按同一标准验收。
    /// 这里只返回正文，不记录原始响应。
    static func actionCompletionText(
        _ data: Data,
        type: EngineConfig.EngineType,
        engine: String
    ) throws -> String {
        try checkResponseBody(data, engine: engine)

        switch type {
        case .openAICompatible:
            struct Response: Decodable {
                struct Choice: Decodable {
                    struct Message: Decodable { let content: String? }
                    let message: Message?
                    let finish_reason: String?
                }
                let choices: [Choice]
            }
            let decoded: Response
            do {
                decoded = try JSONDecoder().decode(Response.self, from: data)
            } catch {
                throw actionStreamMalformed(engine)
            }
            guard let first = decoded.choices.first, let reason = first.finish_reason else {
                throw actionStreamIncomplete(engine)
            }
            try validateOpenAIFinishReason(reason, engine: engine)
            for choice in decoded.choices.dropFirst() {
                guard let otherReason = choice.finish_reason else {
                    throw actionStreamIncomplete(engine)
                }
                try validateOpenAIFinishReason(otherReason, engine: engine)
            }
            guard let text = first.message?.content,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ServiceError.emptyResponse(engine)
            }
            return text

        case .gemini:
            struct Response: Decodable {
                struct Candidate: Decodable {
                    struct Content: Decodable {
                        let parts: [ActionTextPart]?
                    }
                    let content: Content?
                    let finishReason: String?
                }
                struct PromptFeedback: Decodable { let blockReason: String? }
                let candidates: [Candidate]?
                let promptFeedback: PromptFeedback?
            }
            let decoded: Response
            do {
                decoded = try JSONDecoder().decode(Response.self, from: data)
            } catch {
                throw actionStreamMalformed(engine)
            }
            if let block = decoded.promptFeedback?.blockReason, !block.isEmpty {
                throw actionStreamFiltered(engine)
            }
            guard let candidates = decoded.candidates, !candidates.isEmpty else {
                throw actionStreamIncomplete(engine)
            }
            for candidate in candidates {
                guard let reason = candidate.finishReason else {
                    throw actionStreamIncomplete(engine)
                }
                try validateGeminiFinishReason(reason, engine: engine)
            }
            guard let text = candidates[0].content?.parts?.map(\.answer).joined(),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ServiceError.emptyResponse(engine)
            }
            return text

        case .deepL:
            throw ServiceError.unsupportedEngine(engine)
        }
    }

    fileprivate static func validateOpenAIFinishReason(_ reason: String, engine: String) throws {
        switch reason {
        case "stop":
            return
        case "content_filter":
            throw actionStreamFiltered(engine)
        default:
            throw actionStreamIncomplete(engine)
        }
    }

    fileprivate static func validateGeminiFinishReason(_ reason: String, engine: String) throws {
        switch reason {
        case "STOP":
            return
        case "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII",
             "IMAGE_SAFETY", "MALFORMED_FUNCTION_CALL":
            throw actionStreamFiltered(engine)
        default:
            throw actionStreamIncomplete(engine)
        }
    }

    fileprivate static func actionStreamIncomplete(_ engine: String) -> ServiceError {
        .apiError(engine, "stream_incomplete")
    }

    fileprivate static func actionStreamFiltered(_ engine: String) -> ServiceError {
        .apiError(engine, "stream_filtered")
    }

    fileprivate static func actionStreamMalformed(_ engine: String) -> ServiceError {
        .apiError(engine, "stream_malformed")
    }

    static func streamText(_ payload: String, type: EngineConfig.EngineType, engine: String) throws -> String? {
        let data = Data(payload.utf8)
        if payload.contains("\"error\"") { try checkResponseBody(data, engine: engine) }
        guard let text = extractChunk(from: data, type: type), !text.isEmpty else { return nil }
        return text
    }
    
    /// 从一条 SSE 数据里取出增量文本（解析失败返回 nil，跳过该行即可）
    private static func extractChunk(from data: Data, type: EngineConfig.EngineType) -> String? {
        switch type {
        case .openAICompatible:
            struct Chunk: Decodable {
                struct Choice: Decodable {
                    struct Delta: Decodable { let content: String? }
                    let delta: Delta?
                }
                let choices: [Choice]?
            }
            guard let decoded = try? JSONDecoder().decode(Chunk.self, from: data) else { return nil }
            return decoded.choices?.first?.delta?.content
            
        case .gemini:
            struct Chunk: Decodable {
                struct Candidate: Decodable {
                    struct Content: Decodable {
                        struct Part: Decodable { let text: String? }
                        let parts: [Part]?
                    }
                    let content: Content?
                }
                let candidates: [Candidate]?
            }
            guard let decoded = try? JSONDecoder().decode(Chunk.self, from: data) else { return nil }
            return decoded.candidates?.first?.content?.parts?.first?.text
            
        case .deepL:
            return nil
        }
    }
    
    // MARK: - 请求构造
    
    private func makeOpenAIRequest(
        config: EngineConfig,
        apiKey: String,
        messages: [ChatMessage],
        stream: Bool,
        disableThinking: Bool = false,
        temperature: Double? = nil,
        topP: Double? = nil
    ) throws -> URLRequest {
        guard let url = URL(string: config.apiURL) else { throw URLError(.badURL) }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if stream {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        }
        
        var body: [String: Any] = [
            "model": config.modelName,
            "messages": messages.map { message in
                ["role": message.role.rawValue, "content": openAIContent(message.parts)]
            }
        ]
        if stream { body["stream"] = true }
        if disableThinking { body["thinking"] = ["type": "disabled"] }
        if let temperature { body["temperature"] = temperature }
        if let topP { body["top_p"] = topP }
        
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
    
    /// 纯文字就发字符串（兼容性最好，也能吃到前缀缓存）；
    /// 带图片才升级成 content 数组，这是 OpenAI 的多模态格式。
    private func openAIContent(_ parts: [MessagePart]) -> Any {
        if parts.count == 1, case .text(let text) = parts[0] {
            return text
        }
        
        // generatedImage 是展示用的，滤掉，绝不发给模型
        return parts.compactMap { part -> [String: Any]? in
            switch part {
            case .text(let text):
                return ["type": "text", "text": text]
            case .image(let image):
                return [
                    "type": "image_url",
                    "image_url": ["url": "data:\(image.mimeType);base64,\(image.base64)"],
                ]
            case .generatedImage:
                return nil
            }
        }
    }
    
    private func makeGeminiRequest(
        config: EngineConfig,
        apiKey: String,
        messages: [ChatMessage],
        stream: Bool,
        temperature: Double? = nil,
        topP: Double? = nil
    ) throws -> URLRequest {
        let method = stream ? "streamGenerateContent" : "generateContent"
        var urlString = config.apiURL.replacingOccurrences(of: "{{MODEL}}", with: config.modelName)
        urlString = urlString.replacingOccurrences(of: ":generateContent", with: ":\(method)")
        urlString += (urlString.contains("?") ? "&" : "?") + "key=\(apiKey)"
        if stream { urlString += "&alt=sse" }
        
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        // Gemini 没有 system role：把 system 提示词并入首条用户消息，兼容性最好
        var systemText: String?
        var contents: [[String: Any]] = []
        
        for message in messages {
            switch message.role {
            case .system:
                systemText = (systemText.map { $0 + "\n" } ?? "") + message.content
                
            case .user:
                let parts = geminiParts(message.parts, prepending: systemText)
                systemText = nil
                contents.append(["role": "user", "parts": parts])
                
            case .assistant:
                contents.append(["role": "model", "parts": geminiParts(message.parts)])
            }
        }
        
        var body: [String: Any] = ["contents": contents]
        var generationConfig: [String: Any] = [:]
        if let temperature { generationConfig["temperature"] = temperature }
        if let topP { generationConfig["topP"] = topP }
        if !generationConfig.isEmpty { body["generationConfig"] = generationConfig }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
    
    /// Gemini 的多模态格式：文字是 {"text": ...}，图片是 {"inline_data": {...}}
    private func geminiParts(_ parts: [MessagePart], prepending prefix: String? = nil) -> [[String: Any]] {
        var result: [[String: Any]] = []
        
        if let prefix, !prefix.isEmpty {
            result.append(["text": prefix])
        }
        
        for part in parts {
            switch part {
            case .text(let text):
                result.append(["text": text])
            case .image(let image):
                result.append([
                    "inline_data": [
                        "mime_type": image.mimeType,
                        "data": image.base64,
                    ]
                ])
            case .generatedImage:
                continue
            }
        }
        
        return result
    }
    
    // MARK: - 响应解析
    
    /// 非 200 响应统一拼成带状态码的 detail。
    ///
    /// 状态码必须始终在 detail 里：APIProblem 的 404 / 400 / 401 / 429 / 502 / 503
    /// 全靠它判断；只在响应体为空时才带的话，真实流量里带响应体的错误会落到 unknown，
    /// 把原始 JSON 甩给用户，动作也给成「重试」而不是「去设置」。
    /// 流式、非流式、DeepL 三条路径共用这一个实现。
    static func apiErrorDetail(statusCode: Int, body: String) -> String {
        let trimmed = String(body.prefix(300))
        return trimmed.isEmpty ? "HTTP \(statusCode)" : "HTTP \(statusCode): \(trimmed)"
    }

    static func checkResponseBody(_ data: Data, engine: String) throws {
        guard data.contains(where: { ![9, 10, 13, 32].contains($0) }) else {
            throw ServiceError.emptyResponse(engine)
        }
        // HTTP 200 也可能包含 JSON 错误；只做分类，不回显。
        if data.range(of: Data("\"error\"".utf8)) != nil,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = json["error"], !(error is NSNull) {
            throw ServiceError.apiError(engine, String(String(decoding: data.prefix(2048), as: UTF8.self).prefix(300)))
        }
    }
    
    private func send(_ request: URLRequest, engine: String, directPolish: Bool = false) async throws -> Data {
        func transport() -> URLSession {
            #if DEBUG
            if let testTransport { return testTransport }
            #endif
            return directPolish ? Self.polishPool.current : session
        }
        try Task.checkCancellation()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport().data(for: request)
        } catch {
            // 死连接：换新会话重试一次
            try Task.checkCancellation()
            guard Self.isStaleConnectionError(error) else { throw error }
            if directPolish { Self.polishPool.rotate() } else { resetSession() }
            (data, response) = try await transport().data(for: request)
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw ServiceError.apiError(engine, Self.apiErrorDetail(statusCode: http.statusCode, body: body))
        }
        try Self.checkResponseBody(data, engine: engine)
        return data
    }
    
    func parseOpenAI(_ data: Data, engine: String, forVoicePolish: Bool = false) throws -> LLMCompletion {
        struct Response: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable {
                    let content: String?
                    let refusal: String?
                }
                let message: Message?
                let finish_reason: String?
            }
            struct Usage: Decodable {
                struct PromptDetails: Decodable {
                    let cached_tokens: Int?
                }
                struct CompletionDetails: Decodable {
                    let reasoning_tokens: Int?
                }
                let prompt_tokens: Int?
                let completion_tokens: Int?
                let prompt_cache_hit_tokens: Int?
                let prompt_tokens_details: PromptDetails?
                let completion_tokens_details: CompletionDetails?
            }
            let choices: [Choice]?
            let usage: Usage?
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        if forVoicePolish, let choice = decoded.choices?.first {
            if let reason = choice.finish_reason { try Self.validateOpenAIFinishReason(reason, engine: engine) }
            if choice.message?.refusal?.isEmpty == false { throw Self.actionStreamFiltered(engine) }
        }
        guard let text = decoded.choices?.first?.message?.content, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ServiceError.emptyResponse(engine)
        }

        let usage: LLMUsage?
        if let raw = decoded.usage,
           let input = raw.prompt_tokens,
           let output = raw.completion_tokens {
            usage = LLMUsage(
                inputTokens: input,
                outputTokens: output,
                cachedInputTokens: raw.prompt_cache_hit_tokens
                    ?? raw.prompt_tokens_details?.cached_tokens,
                reasoningTokens: raw.completion_tokens_details?.reasoning_tokens
            )
        } else {
            usage = nil
        }
        return LLMCompletion(text: text, usage: usage)
    }
    
    func parseGemini(_ data: Data, engine: String, forVoicePolish: Bool = false) throws -> LLMCompletion {
        struct Response: Decodable {
            struct Candidate: Decodable {
                struct Content: Decodable {
                    let parts: [ActionTextPart]?
                }
                let content: Content?
                let finishReason: String?
            }
            struct UsageMetadata: Decodable {
                let promptTokenCount: Int?
                let candidatesTokenCount: Int?
                let cachedContentTokenCount: Int?
                let thoughtsTokenCount: Int?
            }
            struct Feedback: Decodable { let blockReason: String? }
            let promptFeedback: Feedback?
            let candidates: [Candidate]?
            let usageMetadata: UsageMetadata?
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        let first = decoded.candidates?.first
        if forVoicePolish {
            if decoded.promptFeedback?.blockReason?.isEmpty == false { throw Self.actionStreamFiltered(engine) }
            if let reason = first?.finishReason { try Self.validateGeminiFinishReason(reason, engine: engine) }
        }
        let parts = first?.content?.parts
        let answer = forVoicePolish ? parts?.map(\.answer).joined() : parts?.first?.text
        guard let text = answer, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ServiceError.emptyResponse(engine)
        }

        let usage: LLMUsage?
        if let raw = decoded.usageMetadata,
           let input = raw.promptTokenCount,
           let output = raw.candidatesTokenCount {
            usage = LLMUsage(
                inputTokens: input,
                outputTokens: output,
                cachedInputTokens: raw.cachedContentTokenCount,
                reasoningTokens: raw.thoughtsTokenCount
            )
        } else {
            usage = nil
        }
        return LLMCompletion(text: text, usage: usage)
    }
}
