//
//  ChatViewModel.swift
//  KoK
//
//  快速问答面板的状态：消息列表、流式输出、发送 / 停止 / 重生成。
//  对话只保存在内存里，关掉就重来，不落盘。
//

import SwiftUI
import Combine
import AppKit
import ApplicationServices

// MARK: - 自动生图路由

/// 模型在回复里携带标记块，客户端解析后自动调用生图服务（合并判断方案）。
/// 模型想在回复最开头输出 `<kok-image-gen>提示词</kok-image-gen>`，
/// 客户端把标记块从显示文本里剥掉，拿提示词去生图，图出来后贴到同一条消息上。
enum ImageGenIntentMarker {
    static let open = "<kok-image-gen>"
    static let close = "</kok-image-gen>"
    
    /// 附加到对话系统提示词末尾的路由规则（生图服务已配置时才附加）
    static let routingInstruction = """
    [自动路由规则]
    当用户明确要求现在生成一张图片时（例如“生成/画/做一张…”“帮我做一张海报”，或结合对话中已有的参考图生成新图），你必须严格在回复最开头输出一个标记块，块内是把用户需求改写成的完整英文提示词（画面内容、风格、构图、光照都要写全）：

    <kok-image-gen>
    你的英文提示词写在这里
    </kok-image-gen>

    标记块之后另起一段，用与用户相同的语言简短说明你将要生成的内容。图片随后会自动出现。
    其余情况（提问、分析、翻译、闲聊，以及“描述/分析这张图”这类看图任务）一律禁止输出该标记。
    """
    
    /// 流式阶段：剥掉标记区，返回当前应该显示的文字。
    /// 前缀未决（可能是标记的开头）或标记未闭合时返回空串。
    static func visiblePrefix(_ buffer: String) -> String {
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        if open.hasPrefix(trimmed) || trimmed.hasPrefix(open) {
            guard let closeRange = trimmed.range(of: close) else { return "" }
            return String(trimmed[closeRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return buffer
    }
    
    /// 流式阶段：开头标记已闭合时返回其中的提示词（原始内容，未清洗）
    static func promptIfClosed(_ buffer: String) -> String? {
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(open) else { return nil }
        let afterOpen = trimmed.index(trimmed.startIndex, offsetBy: open.count)
        guard let closeRange = trimmed.range(of: close, range: afterOpen..<trimmed.endIndex) else { return nil }
        return String(trimmed[afterOpen..<closeRange.lowerBound])
    }
    
    /// 流结束后兜底：标记出现在任意位置也认。
    /// 返回 (去掉标记块后的干净文本, 标记内的原始提示词)。
    static func extractFull(_ text: String) -> (clean: String, prompt: String)? {
        guard let openRange = text.range(of: open) else { return nil }
        guard let closeRange = text.range(of: close, range: openRange.upperBound..<text.endIndex) else { return nil }
        let prompt = String(text[openRange.upperBound..<closeRange.lowerBound])
        var clean = text
        clean.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
        return (clean.trimmingCharacters(in: .whitespacesAndNewlines), prompt)
    }
}

@MainActor
final class ChatViewModel: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var input: String = ""
    @Published var isStreaming: Bool = false
    @Published var errorMessage: String?
    /// 错误条上可点的下一步。nil = 只显示文字，不给按钮。
    @Published var errorAction: ErrorAction?
    @Published var copyFeedback: Bool = false
    @Published private(set) var canUndoConversationClear = false
    /// 中性提示（自己会消失）：不是错误，只是告诉用户「这次没什么可做的」。
    /// 用在「按了快捷键但这次没有可用结果」上，避免按了之后屏幕上什么都没发生。
    @Published var notice: String?
    private var noticeTask: Task<Void, Never>?
    private var copyFeedbackTask: Task<Void, Never>?
    private var conversationClearUndoTask: Task<Void, Never>?
    private struct ConversationClearSnapshot {
        let messages: [ChatMessage]
        let input: String
        let context: SelectionProvider.Capture?
        let currentTransformCardId: UUID?
        let activeAction: ChatAction
    }
    private var conversationClearSnapshot: ConversationClearSnapshot?
    /// 结果历史里正在看详情的那一条（nil = 显示列表）。
    /// 点历史条目只打开它，不触发任何模型调用。
    @Published var historyDetail: ResultStore.Record?
    
    /// 复制 / 替换用的剪贴板。生产路径是通用剪贴板；
    /// 单元测试注入一个独立命名的剪贴板，回归时也不会污染用户正在用的那个。
    var pasteboard: NSPasteboard = .general
    
    /// 每次面板弹出时自增，视图据此把焦点交给输入框
    @Published var focusRequest: Int = 0
    
    /// 本次要附带的选中内容（文本 / 图片）
    @Published var context: SelectionProvider.Capture?
    /// 是否正在录音
    @Published var isListening = false
    /// 松手后的短暂收尾：等最终转写 + 抓选区，这段时间仍显示语音 HUD
    @Published var isTranscribing = false
    /// 生图模式：输入框的内容当提示词，截图/图片上下文当参考图
    @Published var isImageMode = false
    /// 当前动作（临时状态：下一条消息按它处理，发完回到默认「问答」）
    @Published var activeAction: ChatAction = .chat
    /// 是否正在生图
    @Published var isGeneratingImage = false
    /// 生成尺寸（auto 时不传 size，由模型决定）
    @Published var imageSize: ImageGenSize = .auto
    /// 语音相关错误（权限、没听清等）
    @Published var voiceError: String?
    /// 正在预览的附件图（点缩略图打开；Esc / 点背景 / 关闭按钮退出）
    @Published var previewImage: ImageAttachment?
    
    let voice: VoiceRecognizing
    /// 朗读引擎（系统 TTS）。测试时注入假的实现，不真的发声。
    let speech: SpeechEngine
    /// 当前正在朗读的按钮 / 位置；nil = 没在朗读。
    @Published private(set) var speakingPronunciation: PronunciationSlot?
    private var pronunciationToken: UUID?
    private var pronunciationText: String?
    private var voiceCountdownTask: Task<Void, Never>?
    private var voiceStartTask: Task<Void, Never>?
    private var voiceFinalizeTask: Task<Void, Never>?
    /// 本次录音是否需要抓取选中内容
    private var wantsSelection = false
    
    /// 语音刚识别完、还没发送的那一轮（关闭自动发送时等用户确认）。
    /// 记下这一轮之前的输入与上下文：取消时只撤销这一轮语音加进来的东西，
    /// 用户自己打的字、从翻译卡片「追问」带进来的上下文原样保留。
    private struct PendingVoiceRound {
        var previousInput: String
        var previousContext: SelectionProvider.Capture?
        var replacedContext: Bool
        /// 这一轮语音放进输入框的原文；用户自己改过之后，取消时就不能再覆盖草稿。
        var stagedInput: String
    }
    private var pendingVoiceRound: PendingVoiceRound?
    
    /// 距离录音时长上限还剩多少秒（录音过程中更新；不在录时为 nil）
    @Published private(set) var voiceSecondsRemaining: Int?
    /// 录音时长上限（秒）。默认 60；单元测试把它调短，免得等一分钟。
    var voiceMaxSeconds: TimeInterval = VoiceInputService.maxRecordingSeconds
    /// 语音权限检查与申请：单元测试注入「不需要权限 / 已授权」，避免触发系统权限弹窗
    var voicePermissionCheck: () -> Bool = { VoiceInputService.needsPermission }
    var voicePermissionRequest: () async -> (microphone: Bool, speech: Bool) = {
        await VoiceInputService.requestPermissions()
    }
    /// 「辅助功能」授权状态检查（单元测试注入固定值，不读真实系统权限）。
    /// 录音期间临时装的全局 Esc 监听在 macOS 上依赖这个授权，HUD 据此提示。
    var accessibilityTrustCheck: () -> Bool = { Permissions.accessibilityTrusted }
    /// 当前是否已获得辅助功能授权
    var accessibilityTrusted: Bool { accessibilityTrustCheck() }
    /// ⌘3 语音提问识别完成后是否直接发送。默认开启，可在设置 ▸ 语音里关掉。
    var voiceAutoSendCheck: () -> Bool = {
        (UserDefaults.standard.object(forKey: "voice_chat_auto_send") as? Bool) ?? true
    }
    /// 当前语音提问是否自动发送
    var voiceAutoSendEnabled: Bool { voiceAutoSendCheck() }
    /// 聆听卡片的提示文案
    var voiceListeningPrompt: String {
        voiceAutoSendEnabled ? "说吧，松开后直接发送" : "说吧，松开后确认发送"
    }
    /// 收尾阶段的提示文案
    var voiceTranscribingPrompt: String {
        voiceAutoSendEnabled ? "正在整理并发送…" : "正在整理…"
    }
    /// 语音 HUD 底部提示：未授权时如实说明 Esc 取消不可用并给出 ✕ 退路
    var voiceHint: String {
        VoiceHUDCopy.hint(
            accessibilityTrusted: accessibilityTrusted,
            listening: isListening,
            autoSend: voiceAutoSendEnabled
        )
    }
    
    /// 「把面板提到前台」的回调。
    /// 语音与截图都会先以不抢焦点的方式工作（否则抓不到原 App 的选中内容），
    /// 拿到结果后再统一交给控制器把面板显示出来。
    var onNeedsForeground: (() -> Void)?
    /// 「收起面板」的回调（替换选中文本时要把面板让开）
    var onRequestHide: (() -> Void)?

    /// 把文字写回来源 App 的实现。生产路径走 `WriteBack`；单元测试注入假实现，
    /// 不真的激活别的 App、不真的发 ⌘V、不真的动用户的剪贴板。
    var writeBackProvider: (String, NSRunningApplication?, NSPasteboard) async -> WriteBack.Outcome = {
        text, target, pasteboard in
        await WriteBack.write(text, into: target, pasteboard: pasteboard)
    }

    /// 这个 App 能不能当写回目标。生产路径只排除 KoK 自己；
    /// 单元测试注入固定答案（测试进程本身不是 KoK，但也不该被当成用户的目标 App）。
    var isWritableTarget: (NSRunningApplication) -> Bool = { app in
        app.bundleIdentifier != Bundle.main.bundleIdentifier
    }

    /// 使用数据记录。生产路径写本机（只记动作类型 / 耗时 / App 类别，不记任何内容）；
    /// 单元测试注入空实现，不往用户真实的数据文件里添东西。
    var usageRecorder: (UsageEventKind, TimeInterval?, NSRunningApplication?) -> Void = {
        kind, duration, app in
        UsageMetricsStore.shared.record(kind, duration: duration, app: app)
    }

    /// 记一条使用数据：只记动作类型、耗时与来源 App 类别，不记任何内容。
    private func recordUsage(_ kind: UsageEventKind, since start: Date?) {
        usageRecorder(kind, start.map { Date().timeIntervalSince($0) }, lastSourceApp)
    }

    private var cancellables = Set<AnyCancellable>()
    
    /// 两个存储都可以注入（单元测试用临时目录）；不传就用生产环境的单例。
    /// 默认参数写成 nil 而不是 .shared：.shared 是 @MainActor 的静态属性，
    /// 在非隔离上下文里当默认参数会触发 Swift 6 的并发检查错误。
    init(
        resultStore: ResultStore? = nil,
        conversationStore: ConversationStore? = nil,
        voice: VoiceRecognizing? = nil,
        speech: SpeechEngine? = nil
    ) {
        self.resultStore = resultStore ?? .shared
        self.conversationStore = conversationStore ?? .shared
        self.voice = voice ?? VoiceInputService()
        self.speech = speech ?? SystemSpeechEngine()
        self.speech.onFinish = { [weak self] id in
            self?.speechDidFinish(id)
        }
        // voice 是内层 ObservableObject，它自己的变化不会触发外层视图刷新，
        // 这里把它的变更转发出去，聆听时的实时转写才能显示出来。
        // 注意用 self.：init 的参数 voice 会遮蔽同名属性
        self.voice.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        
        // 结果历史的变化同样要转发给视图（工具栏的历史按钮、弹窗）
        // 注意用 self.：init 的参数 resultStore 会遮蔽同名属性
        self.resultStore.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // 主面板的引擎名与空态直接读 EngineManager；设置里新增 / 切换模型后，
        // 这里必须跟着刷新，不能等下一次打开面板才恢复。
        engineManager.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        
        // 消息有变化就按需落盘（开关关着时是空操作）
        $messages
            .dropFirst()
            .sink { [weak self] newValue in
                guard let self else { return }
                // 「新对话」后只要开始了下一轮，就不再允许撤销回上一段内容。
                if !newValue.isEmpty { self.finalizeConversationClearUndo() }
                self.scheduleConversationSave()
            }
            .store(in: &cancellables)
        
        if let saved = UserDefaults.standard.string(forKey: "image_gen_size"),
           let size = ImageGenSize(rawValue: saved) {
            imageSize = size
        }
        
        if let saved = UserDefaults.standard.string(forKey: directionKey),
           let stored = TranslateDirection(rawValue: saved) {
            direction = stored
        }
        
        restoreConversationIfEnabled()
    }
    
    func selectImageSize(_ size: ImageGenSize) {
        imageSize = size
        UserDefaults.standard.set(size.rawValue, forKey: "image_gen_size")
    }
    
    let engineManager = EngineManager.shared
    
    private let service = LLMClient()
    private var streamTask: Task<Void, Never>?
    /// 自动路由触发的生图任务（与 ✨ 手动模式共用 isGeneratingImage 状态）
    private var imageGenTask: Task<Void, Never>?
    /// 生图完成但流还没结束时先挂在这里，流结束后再贴到消息上
    private var pendingGenerated: GeneratedImage?
    private var pendingForId: UUID?
    /// 自动路由生图时的提示词（进结果历史用）
    private var pendingImagePrompt: String?
    private var streamFinished = false
    /// 每条流式请求的标识：被取消的旧任务不允许再改新请求的状态
    private var activeStreamId: UUID?
    
    /// 送入模型的最大历史条数（约 10 轮）
    private let maxContextMessages = 20
    
    /// v5：生图从产品主路径移除。保留代码，但不再暴露入口，
    /// 也不再让模型通过标记块自动路由到生图。
    private static let imageGenerationEnabled = false
    
    // MARK: - 变换（零输入动作：选中 → 翻译 / 总结 / 润色）
    
    /// 翻译方向（只在「翻译」动作下出现）
    @Published var direction: TranslateDirection = .auto
    
    /// 结果历史（翻译 / 总结 / 润色 / 生图）。真正的存储与淘汰策略在 ResultStore。
    let resultStore: ResultStore
    var history: [ResultStore.Record] { resultStore.records }
    
    private let translationService = UnifiedTranslationService()
    /// 变换卡片的流来源。生产路径为 nil（走真实服务）；单元测试注入一个不联网的流，
    /// 用来验证失败 / 中止 / 中断三种收尾。
    var transformStreamProvider: ((ChatAction, EngineConfig, String) -> AsyncThrowingStream<String, Error>)?
    
    /// 问答的流来源。生产路径为 nil（走真实服务）；单元测试注入一个不联网的流，
    /// 用来验证看门狗超时等收尾。
    var chatStreamProvider: ((EngineConfig, [ChatMessage]) -> AsyncThrowingStream<String, Error>)?
    private var transformTask: Task<Void, Never>?
    /// 正在流式输出的那条问答回答（变换卡片用 runningTransformCardId）
    private var runningChatMessageId: UUID?
    
    /// 流式已经出了一部分内容才断：这条回答标成不完整。
    /// 恢复后要显示「内容不完整」，也不能当成完整内容复制或带进下一次请求。
    private func markChatIncomplete(_ id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].incomplete = true
    }

    /// 切去翻译 / 抓选区失败前，把仍在流式的问答安全收尾：
    /// 已经流出的半截回答标成「不完整」，空占位直接撤掉，并作废仍在路上的旧任务。
    /// 否则旧任务晚到时会因 activeStreamId 不再匹配而直接返回，半截回答会被当成完整内容。
    private func settleRunningChat() {
        guard streamTask != nil || runningChatMessageId != nil else { return }
        streamTask?.cancel()
        streamTask = nil
        if let id = runningChatMessageId {
            if content(of: id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                discardEmptyPlaceholder(id)
            } else {
                markChatIncomplete(id)
            }
            runningChatMessageId = nil
        }
        streamFinished = true
        isStreaming = false
        pendingGenerated = nil
        pendingForId = nil
    }
    
    /// 正在流式输出、还没出结果的那张变换卡片。
    /// 换动作 / 停止时要把这张卡收尾，否则会留一张永远「正在处理…」的僵尸卡片。
    private var runningTransformCardId: UUID?
    /// 当前动作对应的结果卡片。旧翻译卡片仍然留在 messages 里作为历史，
    /// 但翻译 / 总结 / 润色模式只展示这一张。
    @Published private(set) var currentTransformCardId: UUID?
    /// 最近一次抓取时的来源 App（「替换」时切回它再粘贴）
    private var lastSourceApp: NSRunningApplication?

    /// 本轮抓取时，来源 App 里有没有选区。
    ///
    /// - `nil`：这一轮没有抓过（未知）
    /// - `true`：抓到了选区
    /// - `false`：抓过，确实没有选区
    ///
    /// 只有 `false` 才允许把回答插到那个 App 的光标处：粘到有选区的 App 会覆盖用户选中的内容，
    /// 而我们分不清一条回答是「解释」还是「改写」——宁可少一个按钮，也不毁掉用户的东西。
    private(set) var captureHadSelection: Bool?

    /// 面板被重新打开、这一轮不打算抓选区时调用（⌘3 点按、状态栏入口）。
    /// 上一轮留下的「没有选区」结论不能带到新一轮：用户可能已经选中别的东西了。
    func noteRoundWithoutCapture() {
        captureHadSelection = nil
    }

    private let directionKey = "translation_direction"
    
    /// 可选的对话持久化（默认关；开关在「设置 ▸ 个人 ▸ 保存与清理」）
    private let conversationStore: ConversationStore
    private static let keepConversationKey = "keep_conversation"
    private var conversationSaveTask: Task<Void, Never>?
    
    var selectedEngineName: String {
        activeAction.usesTranslationPath
            ? engineManager.selectedEngine?.name ?? "选择服务"
            : engineManager.selectedChatEngine?.name ?? "选择服务"
    }
    
    var canSend: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isStreaming && !isGeneratingImage
    }
    
    // MARK: - 外部动作
    
    func requestFocus() {
        focusRequest += 1
    }
    
    /// 引擎列表随动作切换：翻译用翻译引擎（可能是 DeepL），其余用对话引擎
    func selectEngine(id: UUID) {
        if activeAction.usesTranslationPath {
            engineManager.selectEngine(id: id)
        } else {
            engineManager.selectChatEngine(id: id)
        }
    }
    
    // MARK: - 变换动作（⌘2 开场：抓取选中 → 立即翻译）
    
    /// 当前动作的变换卡片（可能还在流式输出，也可能是失败后的空卡片）
    private var currentTransformCard: ChatMessage? {
        currentTransformCardId.flatMap { id in messages.first { $0.id == id } }
    }
    
    /// 面板当前展示的消息。
    ///
    /// - 提问模式：完整时间线，含历史翻译卡片，按消息产生顺序排列；
    /// - 翻译 / 总结 / 润色等动作模式：只显示本次动作的结果卡片，旧对话暂时收起。
    var displayedMessages: [ChatMessage] {
        let visible = messages.filter { !$0.hidden }
        guard activeAction != .chat else { return visible }
        return currentTransformCard.map { [$0] } ?? []
    }

    /// 恢复对话 / 构造预览时，把最后一张变换卡片登记为当前卡片。
    func adoptLatestTransformCardAsCurrent() {
        currentTransformCardId = messages.last(where: { $0.transformSource != nil })?.id
    }

    /// 当前动作有没有结果卡片（不管它这次成没成功）
    var hasTransformCard: Bool { currentTransformCard != nil }
    
    /// 语音错误条上要不要给「去授权」：只有权限被拒才给。
    /// （按住说话途中不自动弹系统设置，那会打断用户；但错误条上必须能点。）
    var voiceErrorIsPermission: Bool {
        guard let voiceError else { return false }
        return voiceError == VoiceInputService.VoiceError.microphoneDenied.localizedDescription
            || voiceError == VoiceInputService.VoiceError.speechDenied.localizedDescription
    }
    
    /// 语音错误条上的「去授权」。生产路径跳系统设置面板；
    /// 抽成可注入是为了能在测试里验证「被拒之后确实有下一步」，而不真的弹系统设置。
    var onRequestVoicePermission: (() -> Void)?
    
    func requestVoicePermission() {
        if let onRequestVoicePermission {
            onRequestVoicePermission()
        } else {
            Task { await Permissions.grantVoice() }
        }
    }
    
    /// 一个可用模型都没有：空态要提示去设置里添加服务商
    var needsEngineSetup: Bool { engineManager.engines.isEmpty }
    
    /// 空态里的「打开设置」
    func requestOpenEngineSettings() {
        onOpenSettings?(.models)
    }
    
    /// 面板上最后一条可见的助手消息（卡片或回答）
    private var lastVisibleAssistant: ChatMessage? {
        displayedMessages.last { $0.role == .assistant }
    }
    
    /// 面板上有没有可见的助手消息
    var hasVisibleAssistant: Bool { lastVisibleAssistant != nil }
    
    /// ⌘C 复制最近一条有内容的助手消息（翻译卡片或问答回答）
    private var lastCopyableMessage: ChatMessage? {
        displayedMessages.last { $0.role == .assistant && $0.canCopyContent }
    }
    
    var canRetranslate: Bool {
        !isStreaming && currentTransformCard?.transformSource != nil
    }
    
    /// ⌘C：复制最近一条回答/译文
    func copyLastResult() {
        guard !isStreaming else { return }
        if let last = lastVisibleAssistant,
           last.transformState == .failed || last.transformState == .interrupted || last.incomplete {
            showNotice("这次没有可复制的内容")
            return
        }
        guard let message = lastCopyableMessage else { return }
        copy(message.content)
    }
    
    /// 错误条上可点的下一步。
    ///
    /// 「重试」只给真的能重试的错误；没选中文字、缺权限、没有引擎这三类重试没用，
    /// 原先错误条永远显示「重试」，点下去是空操作——现在分别给能解决问题的动作。
    enum ErrorAction: Equatable {
        /// 真的可以重试（流式失败 / 超时 / 空响应 / 网络）
        case retry
        /// 去设置 ▸ 服务（没有引擎、Key 无效、模型不存在）
        case openEngineSettings
        /// 去设置 ▸ 通用
        case openGeneralSettings
        /// 去授权辅助功能
        case grantAccessibility
        
        var title: String {
            switch self {
            case .retry: return "重试"
            case .openEngineSettings, .openGeneralSettings: return "去设置"
            case .grantAccessibility: return "去授权"
            }
        }
    }
    
    /// 「去设置」：由控制器注入（测试 target 不含 KoKApp.swift，不能直接引用 AppDelegate）
    var onOpenSettings: ((SettingsTab) -> Void)?
    
    private func setError(_ message: String, action: ErrorAction?) {
        errorMessage = message
        errorAction = action
    }
    
    private func clearError() {
        errorMessage = nil
        errorAction = nil
    }
    
    /// 执行错误条上的动作
    func performErrorAction() {
        switch errorAction {
        case .retry:
            retry()
        case .openEngineSettings:
            onOpenSettings?(.models)
        case .openGeneralSettings:
            onOpenSettings?(.general)
        case .grantAccessibility:
            Permissions.grantAccessibility()
        case .none:
            break
        }
    }
    
    /// 抓不到选区时的处理：清掉未完成/失败的旧动作卡片，保留已完成的翻译历史，
    /// 并给一个能点的下一步。
    ///
    /// 抽成方法并传入权限状态，是为了能在测试里覆盖两条分支——
    /// 测试进程不能真的去模拟 ⌘C 抓选区。
    func handleCaptureFailure(accessibilityTrusted: Bool = AXIsProcessTrusted()) {
        // 这次没有生成新的翻译卡片：动作模式里不要再露出上一张旧卡片。
        currentTransformCardId = nil
        settleRunningChat()
        discardIncompleteTransformCards()
        recordUsage(.captureFailed, since: nil)
        
        if !accessibilityTrusted {
            setError(
                "读取选中文字需要「辅助功能」权限，在「设置 ▸ 通用 ▸ 权限」里可以授权",
                action: .grantAccessibility
            )
        } else {
            setError("未检测到选中的文本，请先选中要处理的文字", action: nil)
        }
    }
    
    /// 只清理失败 / 中止 / 未完成的旧动作卡片（连同它们隐藏的原文消息），
    /// 已完成的翻译卡片保留下来作为历史。
    private func discardIncompleteTransformCards() {
        var index = messages.count - 1
        while index >= 0 {
            let message = messages[index]
            let incomplete = message.transformSource != nil
                && (message.transformState != nil
                    || message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if incomplete {
                messages.remove(at: index)
                if index > 0, messages[index - 1].hidden {
                    messages.remove(at: index - 1)
                    index -= 1
                }
                if currentTransformCardId == message.id {
                    currentTransformCardId = nil
                }
            }
            index -= 1
        }
    }
    
    /// 显示一条会自己消失的提示（不是错误，只是告诉用户这次没什么可做的）。
    func showNotice(_ text: String, seconds: TimeInterval = 2.4) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
    
    /// ⌘R：用同一段原文重新翻译。传 cardId 时只重跑那一张卡片。
    func retranslate(cardId: UUID? = nil) {
        let card = cardId.flatMap { id in messages.first { $0.id == id } } ?? currentTransformCard
        guard let card, let source = card.transformSource else { return }
        runTransform(text: source, action: card.transformAction ?? .translate)
    }
    
    /// ⌘2 入口：抓取当前选中文本，立即翻译（v5：不再让「当前动作」决定入口）
    func beginTransform() {
        activeAction = .translate
        currentTransformCardId = nil
        // 上一次还在流式输出 / 采集的任务先收尾；完成的翻译卡片进入历史，未完成的清掉。
        settleRunningTransformCard()
        discardIncompleteTransformCards()
        transformTask = Task { [weak self] in
            guard let self else { return }
            self.prepareForNewOpening()
            
            // 等一下让快捷键的修饰键先松开，否则 ⌘C 会和它叠加
            try? await Task.sleep(nanoseconds: 50_000_000)
            
            let capture = await SelectionProvider.capture()
            guard !Task.isCancelled else { return }
            
            self.lastSourceApp = capture.sourceApp
            self.captureHadSelection = capture.text?.isEmpty == false
            
            if let text = capture.text, !text.isEmpty {
                self.runTransform(text: text, action: self.activeAction)
            } else {
                self.handleCaptureFailure()
            }
            // 抓不到就给出权限 / 选区提示；已完成的翻译历史不受影响
            
            self.onNeedsForeground?()
        }
    }
    
    /// 零输入动作：把文本交给动作对应的引擎，结果做成一张「变换卡片」。
    /// 返回是否真的开始了这次变换（没有可用引擎时返回 false，只设错误条）。
    @discardableResult
    func runTransform(text: String, action: ChatAction) -> Bool {
        // 旧卡片正在朗读时开始新一轮：先把上一段声音停下。
        stopPronunciation()
        let config = action.usesTranslationPath ? engineManager.selectedEngine : engineManager.selectedChatEngine
        guard let config else {
            setError(
                action.usesTranslationPath
                    ? "请先在「设置 ▸ 服务」里选择一个翻译服务"
                    : "没有可用于「\(action.title)」的对话服务，请先在「设置 ▸ 服务」里添加并启用一个",
                action: .openEngineSettings
            )
            return false
        }
        
        // 新的动作开始时，上一张还在流式输出的卡片先按「已中止」收尾；
        // 只有未完成 / 失败的卡片会被清掉，已完成的翻译卡片保留在历史里。
        // 当前动作的视图只展示新卡片，旧对话不会挤在它上面。
        currentTransformCardId = nil
        settleRunningTransformCard()
        discardIncompleteTransformCards()
        // 上一轮失败留下的「重试」不再适用：这次是新的一段原文
        retryable = nil
        // 正在流式输出的对话也让位：先收尾并标不完整，再开始新动作。
        settleRunningChat()
        
        clearError()
        voiceError = nil
        activeAction = action
        isImageMode = false
        
        // 原文放进一条隐藏的 user 消息：卡片自己会显示原文，但上下文里要有它
        messages.append(ChatMessage(role: .user, parts: [.text(text)], hidden: true))
        var card = ChatMessage(role: .assistant, content: "")
        card.transformSource = text
        card.transformActionId = action.rawValue
        messages.append(card)
        let cardId = card.id
        runningTransformCardId = cardId
        currentTransformCardId = cardId
        
        isStreaming = true
        streamFinished = false
        lastStreamActivity = Date()
        let streamId = UUID()
        activeStreamId = streamId
        let startedAt = Date()
        
        transformTask?.cancel()
        transformTask = Task { [weak self] in
            guard let self else { return }
            var received = false
            
            // 变换路径自己的看门狗：服务端无响应时别让卡片一直转圈
            let watchdog = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    guard !Task.isCancelled, let self else { return }
                    guard self.activeStreamId == streamId else { return }
                    let idle = Date().timeIntervalSince(self.lastStreamActivity)
                    guard idle > self.stallTimeout else { continue }
                    Diagnostics.log("transform: 看门狗超时 \(Int(idle))s 无响应，中止本次请求")
                    // 连接很可能已经死了：清空连接池，免得后续每个请求都复用它继续挂
                    LLMClient.resetConnections()
                    self.setError(
                        "模型服务 \(Int(self.stallTimeout)) 秒没有响应，已中止这次请求。可以点「重试」，或换个服务。",
                        action: .retry
                    )
                    self.markTransformFailed(cardId: cardId, message: Self.FailureNote.timeout)
                    self.recordUsage(.translateFailed, since: startedAt)
                    // 「重试」必须重试这次翻译：把失败记录留在这里。
                    // 不设的话 retry() 会退化成 regenerate()——删掉这张失败卡片、
                    // 改用对话引擎重发一次普通回答，甚至在只有 DeepL 时点了完全没反应。
                    self.retryable = .transform(text: text, action: action)
                    self.transformTask?.cancel()
                    return
                }
            }
            defer { watchdog.cancel() }
            
            do {
                let chunks: AsyncThrowingStream<String, Error>
                if let provider = transformStreamProvider {
                    chunks = provider(action, config, text)
                } else if action.usesTranslationPath {
                    chunks = self.translationService.translateStream(
                        text: text,
                        to: self.makeTarget(for: text),
                        using: config
                    )
                } else {
                    chunks = self.service.stream(
                        messages: [
                            ChatMessage(role: .system, content: action.systemPrompt),
                            ChatMessage(role: .user, content: text),
                        ],
                        using: config
                    )
                }
                
                for try await chunk in chunks {
                    if Task.isCancelled { break }
                    received = true
                    self.lastStreamActivity = Date()
                    self.append(chunk, to: cardId)
                }
                
                guard self.activeStreamId == streamId else { return }
                self.isStreaming = false
                
                if !received, !Task.isCancelled {
                    let message = ServiceError.emptyResponse(config.name).localizedDescription
                    self.setError(message, action: .retry)
                    self.markTransformFailed(cardId: cardId, message: Self.FailureNote.empty)
                    self.recordUsage(.translateFailed, since: startedAt)
                    self.retryable = .transform(text: text, action: action)
                    self.runningTransformCardId = nil
                    return
                }
                
                // 三种零输入动作的结果都进「结果历史」，方便回看与复用。
                // 只有完整完成的卡片才写：半截译文、中止的内容都不该冒充完整结果留在历史里。
                if !Task.isCancelled,
                   let settled = self.messages.first(where: { $0.id == cardId }),
                   settled.transformState == nil {
                    self.addResult(
                        kind: Self.resultKind(for: action),
                        source: text,
                        output: self.content(of: cardId).trimmingCharacters(in: .whitespacesAndNewlines),
                        engine: config.name
                    )
                }
                // 被看门狗取消时保留它设下的 retryable：取消后的收尾不能把「重试」抹掉
                if !Task.isCancelled { self.retryable = nil }
                self.runningTransformCardId = nil
                if !Task.isCancelled { self.recordUsage(.translateCompleted, since: startedAt) }
                
                // 成功收尾不会再改 messages，所以 $messages 的防抖不会自己落盘。
                // 如果最后一段内容与「流真正结束」隔了超过 800ms，那次待落盘读到的还是
                // 正在跑的 id，会把已完成的卡写成 .interrupted，而且之后再没有写入纠正它。
                self.scheduleConversationSave()
            } catch {
                guard self.activeStreamId == streamId else { return }
                self.isStreaming = false
                self.runningTransformCardId = nil
                if !Task.isCancelled {
                    // Key 无效 / 模型不存在这类错误重试没用，给「去设置」而不是「重试」
                    let needsSettings = (error as? ServiceError)?.needsEngineSettings == true
                    if received {
                        // 已经出了一部分内容才断：保留半截并标「未完成」，
                        // 明确告诉用户这不是完整译文。
                        self.setError(
                            "\(action.title)中断：\(error.localizedDescription)。已保留译出的部分。",
                            action: needsSettings ? .openEngineSettings : .retry
                        )
                    } else {
                        self.setError(
                            "\(action.title)失败：\(error.localizedDescription)",
                            action: needsSettings ? .openEngineSettings : .retry
                        )
                    }
                    self.markTransformFailed(cardId: cardId, message: Self.FailureNote.generic)
                    self.retryable = .transform(text: text, action: action)
                    self.recordUsage(.translateFailed, since: startedAt)
                }
            }
        }
        return true
    }
    
    /// 变换卡片还没写出内容就失败时，把「正在处理…」换成一句明确的话，避免永远转圈；
    /// 同时打上收尾标记——失败卡片不能替换回原文，也不能被 ⌘C 复制。
    private func markTransformFailed(cardId: UUID, message: String) {
        guard let index = messages.firstIndex(where: { $0.id == cardId }) else { return }
        if messages[index].content.isEmpty {
            messages[index].parts = [.text("（\(message)）")]
            messages[index].transformState = .failed
        } else {
            // 已经流出过内容：不是「什么都没拿到」，而是「没拿到完整结果」
            messages[index].transformState = .truncated
        }
    }
    
    /// 收尾一张还在跑的变换卡片：
    /// - 已经流出内容的：保留半截并标「已中止」——用户已经看到的东西不该凭空消失，
    ///   行为与问答一致（问答停止时半截回答是留着的）
    /// - 一个字都还没出的：直接撤掉，别留一张空转的卡
    private func settleRunningTransformCard(as state: ChatMessage.TransformState = .aborted) {
        transformTask?.cancel()
        transformTask = nil
        
        guard let id = runningTransformCardId,
              let index = messages.firstIndex(where: { $0.id == id })
        else {
            runningTransformCardId = nil
            return
        }
        
        if messages[index].content.isEmpty {
            messages.remove(at: index)
            if index > 0, messages[index - 1].hidden {
                messages.remove(at: index - 1)
            }
            if currentTransformCardId == id {
                currentTransformCardId = nil
            }
        } else {
            messages[index].transformState = state
        }
        runningTransformCardId = nil
    }
    
    private func content(of id: UUID) -> String {
        messages.first(where: { $0.id == id })?.content ?? ""
    }
    
    // MARK: - 翻译方向 / 历史 / 替换
    
    private func makeTarget(for text: String) -> TranslationTarget {
        let sourceIsChinese = text.range(of: "\\p{Han}", options: .regularExpression) != nil
        let sourceName = sourceIsChinese ? "Simplified Chinese" : "English"
        
        switch direction {
        case .auto:
            return TranslationTarget(
                code: sourceIsChinese ? "EN-US" : "ZH",
                languageName: sourceIsChinese ? "English" : "Simplified Chinese",
                sourceName: sourceName
            )
        default:
            return TranslationTarget(
                code: direction.code,
                languageName: direction.targetName,
                sourceName: sourceName
            )
        }
    }
    
    /// 按当前方向算出目标语言（内部可见：单元测试用它验证方向真的生效）
    func translationTarget(for text: String) -> TranslationTarget {
        makeTarget(for: text)
    }
    
    /// 切换方向后的提示：没有卡片可重译时，明确告诉用户「下次翻译会怎样」
    static func directionNotice(_ direction: TranslateDirection) -> String {
        switch direction {
        case .auto:
            return "下次翻译会自动判断方向（中文译成英文，其余译成中文）"
        default:
            return "下次翻译将译成 \(direction.title)"
        }
    }
    
    /// 换方向：有当前翻译卡片就按新方向重译；没有就只提示下次生效。
    /// 两种情况都给一条明确反馈——原先切完方向界面上什么都不变，只有菜单标题里
    /// 几个灰色小字跟着换。
    func selectDirection(_ newDirection: TranslateDirection) {
        guard direction != newDirection else { return }
        direction = newDirection
        UserDefaults.standard.set(newDirection.rawValue, forKey: directionKey)
        
        guard let card = currentTransformCard,
              card.transformAction == .translate,
              let source = card.transformSource
        else {
            showNotice(Self.directionNotice(newDirection))
            return
        }
        
        // 按新方向重译；旧卡片保留为历史，当前动作只展示新结果。
        // 只有真的开始了重译才说「正在译成 …」；
        // 没有可用的翻译引擎时 runTransform 会给出「去设置」错误条并返回 false，
        // 这时提示要说清方向已切、但这次没有重译。
        if runTransform(text: source, action: .translate) {
            showNotice(newDirection == .auto ? "已切换为自动方向，正在重译…" : "正在译成 \(newDirection.title)…")
        } else {
            showNotice(newDirection == .auto
                       ? "已切换为自动方向，但没有可用的翻译服务"
                       : "已切换为 \(newDirection.title)，但没有可用的翻译服务")
        }
    }
    
    /// 替换选中文本：切回来源 App，用结果覆盖原文。
    ///
    /// v5 的两个细节：
    /// - 先激活、确认来源 App 真的回到前台，再隐藏并粘贴，避免结果落到别的窗口；
    /// - 粘贴前后保存/恢复剪贴板，不让用户原来复制的东西被这次操作弄丢。
    func replaceSelection(cardId: UUID? = nil) {
        let card = cardId.flatMap { id in messages.first { $0.id == id } } ?? currentTransformCard
        guard let card,
              card.transformSource != nil,
              !isStreaming
        else { return }
        
        // 失败 / 中止 / 未完成的卡片不能写回原文：写进去的是错误文案或半截译文。
        // 剪贴板也不碰，保持用户原来的内容。
        guard card.transformState == nil else {
            showNotice("这次\(card.transformAction?.title ?? "处理")没有完成，不能替换回原文")
            return
        }
        
        let result = card.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return }
        
        let what = card.transformAction == .translate ? "译文" : "结果"
        writeBack(result, to: lastSourceApp, what: what, appliedKind: .translateReplaced)
    }

    // MARK: - 写回来源 App（翻译卡 / 问答回答共用）

    /// 把一段文字写回来源 App 的当前位置。
    ///
    /// 真正的粘贴交给 `WriteBack`：面板先让开，目标 App 回到前台之后才粘，
    /// 剪贴板用完还回去。失败一律「文字留在剪贴板 + 一句能照做的提示」，
    /// 绝不出现「界面说写回了，其实没写进去」。
    private func writeBack(
        _ text: String,
        to target: NSRunningApplication?,
        what: String,
        appliedKind: UsageEventKind
    ) {
        guard let target, !target.isTerminated else {
            copy(text)
            setError("来源 App 已关闭或找不到，\(what)已复制到剪贴板", action: nil)
            return
        }

        clearError()
        Diagnostics.log("writeback: 准备写回 \(target.localizedName ?? "?")  长度=\(text.count)")

        // 面板先让位，再激活来源 App；否则面板仍持有 key window，激活可能失败
        onRequestHide?()

        let pasteboard = self.pasteboard
        Task { [weak self] in
            guard let self else { return }
            let outcome = await writeBackProvider(text, target, pasteboard)
            handleWriteBackOutcome(
                outcome,
                text: text,
                target: target,
                what: what,
                appliedKind: appliedKind
            )
        }
    }

    /// 写回失败时统一兜底：文字已经复制到剪贴板，提示要说清为什么没写进去。
    private func handleWriteBackOutcome(
        _ outcome: WriteBack.Outcome,
        text: String,
        target: NSRunningApplication,
        what: String,
        appliedKind: UsageEventKind
    ) {
        switch outcome {
        case .written:
            Diagnostics.log("writeback: 已写入 \(target.localizedName ?? "?")")
            usageRecorder(appliedKind, nil, target)
            KOKAccessibility.announce("已写回原处")
        case .noTarget:
            copy(text)
            setError("来源 App 已关闭或找不到，\(what)已复制到剪贴板", action: nil)
            onNeedsForeground?()
        case .needsAccessibility:
            copy(text)
            setError("写回原处需要「辅助功能」权限，\(what)已复制到剪贴板", action: .grantAccessibility)
            onNeedsForeground?()
        case .secureInput:
            copy(text)
            setError("\(target.localizedName ?? "当前 App") 开着安全输入，不能写回；\(what)已复制到剪贴板", action: nil)
            onNeedsForeground?()
        case .notActivated:
            copy(text)
            setError("来源 App 没有回到前台，\(what)已复制到剪贴板，请手动粘贴", action: nil)
            onNeedsForeground?()
        }
    }

    // MARK: - 问答回答写回原处

    /// 这一轮的回答能不能写回、写到哪。
    ///
    /// 只在「确实抓过一次、而且那次没有选区」时给落点：粘到有选区的 App 会覆盖用户选中的内容，
    /// 而我们分不清一条回答是「解释」还是「改写」——所以有选区时只给复制，不给写回。
    private func makeReplyTarget() -> ChatMessage.ReplyTarget? {
        guard captureHadSelection == false,
              context?.text == nil,
              let app = lastSourceApp,
              !app.isTerminated,
              isWritableTarget(app)
        else { return nil }
        return ChatMessage.ReplyTarget(app: app)
    }

    /// 面板上最后一条助手消息（变换卡片或问答回答）
    private var lastDisplayedAssistant: ChatMessage? {
        displayedMessages.last { $0.role == .assistant }
    }

    /// ⌘↩：把面板上最后一条助手消息送回原处。
    ///
    /// 只看最后一条：它能写回就写回，不能就直说。
    /// 绝不退回去处理更早的那条——用户刚看完的不是它，替他写回去只会毁掉他的内容。
    /// 这个键必须由 KoK 吃掉：否则它会顺着输入框变成「发送」，把用户的草稿发出去。
    func applyLatestResult() {
        guard !isStreaming else { return }

        guard let last = lastDisplayedAssistant else {
            showNotice("这次没有可以写回原处的内容")
            return
        }

        if last.transformSource != nil {
            // 变换卡片走「替换原处」；失败 / 中止 / 未完成的卡片由它自己给出提示
            replaceSelection(cardId: last.id)
            return
        }

        if last.canApplyReply {
            applyAnswer(messageId: last.id)
            return
        }

        showNotice("这条回答不能写回原处，可以按 ⌘C 复制")
    }

    /// 回答行上的「插入光标」按钮：把这一条回答写回它自己的来源 App。
    func applyAnswer(messageId: UUID) {
        guard !isStreaming else { return }
        guard let message = messages.first(where: { $0.id == messageId }) else { return }
        guard message.canApplyReply, let target = message.replyTarget else {
            showNotice("这条回答没有可以写回的位置")
            return
        }
        let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        writeBack(text, to: target.app, what: "回答", appliedKind: .answerApplied)
    }

    /// 翻译卡片上的「继续问」：把原文和译文一起带成上下文，切回提问形态。
    /// 用户不用自己再复制一遍上下文，也不用重新解释「我刚才问的是哪一段」。
    func askAboutCurrentCard() {
        guard let card = currentTransformCard, let source = card.transformSource else {
            showNotice("这次没有可以追问的结果")
            return
        }
        guard card.transformState == nil,
              !card.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showNotice("这次\(card.transformAction == .translate ? "翻译" : "处理")没有完成，不能追问")
            return
        }

        let title = card.transformAction == .translate ? "译文" : "结果"
        let result = card.content.trimmingCharacters(in: .whitespacesAndNewlines)
        var composed = "【原文】\n\(source)\n\n【\(title)】\n\(result)"
        var truncated = false
        if composed.count > SelectionProvider.maxTextLength {
            composed = String(composed.prefix(SelectionProvider.maxTextLength))
            truncated = true
        }

        context = SelectionProvider.Capture(
            text: composed,
            truncated: truncated,
            label: truncated ? "原文与\(title)（已截断）" : "原文与\(title)"
        )
        // 这张卡片来自一次选区抓取，那个选区可能还留在来源 App 里；
        // 这一轮的回答因此不给「写回原处」，只给复制。
        captureHadSelection = nil
        activeAction = .chat
        requestFocus()
    }
    
    // MARK: - 结果历史（翻译 / 总结 / 润色 / 生图）
    
    /// 记一条结果。`imageFile` 只有生图结果才有（images/ 下的文件名）。
    func addResult(kind: ResultStore.Kind, source: String, output: String, engine: String, imageFile: String? = nil) {
        resultStore.add(
            ResultStore.Record(
                id: UUID(),
                kind: kind,
                sourceText: source,
                outputText: output,
                engineName: engine,
                timestamp: Date(),
                imageFile: imageFile
            )
        )
    }
    
    func clearHistory() {
        resultStore.clear()
    }
    
    /// 撤销刚做的清空（3 秒内有效）
    func undoClearHistory() {
        resultStore.undoClear()
    }
    
    func deleteHistoryRecord(_ id: UUID) {
        resultStore.delete(id)
    }
    
    /// 点历史条目：先看详情，不触发任何模型调用（原先一点就直接重跑一遍，要花钱）。
    func openHistoryRecord(_ record: ResultStore.Record) {
        historyDetail = record
    }
    
    func closeHistoryRecord() {
        historyDetail = nil
    }
    
    /// 在详情里点「重新生成」：用同一段原文重新跑一遍对应动作（会再调用一次模型）
    func regenerateHistoryRecord(_ record: ResultStore.Record) {
        historyDetail = nil
        guard !record.sourceText.isEmpty else { return }
        runTransform(text: record.sourceText, action: action(for: record.kind))
    }
    
    /// 历史条目对应的动作（生图没有零输入动作，点了只能复制/打开）
    private func action(for kind: ResultStore.Kind) -> ChatAction {
        switch kind {
        case .translate: return .translate
        case .summarize: return .summarize
        case .polish: return .polish
        case .image: return .chat
        }
    }
    
    /// ChatAction → 历史记录类型
    private static func resultKind(for action: ChatAction) -> ResultStore.Kind {
        switch action {
        case .translate: return .translate
        case .summarize: return .summarize
        case .polish: return .polish
        case .chat: return .summarize
        }
    }
    
    func copyHistoryRecord(_ record: ResultStore.Record) {
        let text = record.outputText.isEmpty ? record.sourceText : record.outputText
        copy(text)
    }
    
    // MARK: - 可选的对话持久化（默认关，开关在「设置 ▸ 个人」）
    
    var keepsConversation: Bool {
        UserDefaults.standard.bool(forKey: Self.keepConversationKey)
    }
    
    /// 消息变化后延迟保存：流式输出每来一段都会触发，抖一下再写盘
    private func scheduleConversationSave() {
        guard keepsConversation else { return }
        conversationSaveTask?.cancel()
        conversationSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, let self, self.keepsConversation else { return }
            // 落盘时把「还在跑的那张卡 / 那条回答」一起算进去：它们不能写成完整
            let runningCard = self.runningTransformCardId
            let runningChat = self.runningChatMessageId
            self.conversationStore.save(
                self.messages.compactMap {
                    Self.storableMessage($0, runningCardId: runningCard, runningChatId: runningChat)
                }
            )
        }
    }
    
    /// ChatMessage → 可落盘的形态。刻意丢掉输入图片（截图/参考图）
    ///
    /// - Parameters:
    ///   - runningCardId: 此刻还在流式输出的那张变换卡片（没有则为 nil）
    ///   - runningChatId: 此刻还在流式输出的那条问答回答（没有则为 nil）
    static func storableMessage(
        _ message: ChatMessage,
        runningCardId: UUID?,
        runningChatId: UUID?
    ) -> ConversationStore.StoredMessage? {
        let text = message.content
        let imageFile = message.parts.compactMap { part -> String? in
            if case .generatedImage(let image) = part { return image.fileURL.lastPathComponent }
            return nil
        }.first
        
        // 全空的消息没必要存
        guard !text.isEmpty || imageFile != nil else { return nil }
        
        return ConversationStore.StoredMessage(
            role: message.role.rawValue,
            text: text,
            hidden: message.hidden,
            transformSource: message.transformSource,
            transformActionId: message.transformActionId,
            // 完整完成也写成显式的 .complete：不能靠「字段缺失」表示完整，
            // 否则恢复侧分不清它和旧版存档。
            //
            // 但这次请求还没跑完就落盘（退出 / 强退 / 崩溃）时绝不能写 complete：
            // 重启后这张半截卡片会变回可以替换回原文的完整卡片。
            transformState: message.id == runningCardId
                ? .interrupted
                : ConversationStore.StoredTransformState(message.transformState),
            // 问答回答还在流式输出就落盘（退出 / 强退 / 崩溃）：恢复后要标「内容不完整」
            incomplete: message.incomplete || message.id == runningChatId,
            generatedImageFile: imageFile
        )
    }
    
    /// 失败卡片上写的那句说明。旧版存档没有状态字段，恢复时靠它把失败卡片认出来。
    private enum FailureNote {
        static let generic = "处理失败"
        static let timeout = "超时中止"
        static let empty = "没有返回内容"
        static let all: Set<String> = [generic, timeout, empty]
    }
    
    /// 恢复出来的变换卡片必须带着收尾状态。
    ///
    /// 存档里写了状态就照它还原（包括显式的 "complete" → 运行时 nil，仍然可以替换回原文）。
    /// 只有确认是旧版存档（没有这个字段）才跑文本启发式：认得出失败说明的按失败恢复
    /// （不可替换、不可复制），其余一律按「未完成」恢复（不可替换，只给复制和重译）。
    private static func restoredTransformState(for item: ConversationStore.StoredMessage) -> ChatMessage.TransformState? {
        guard item.transformSource != nil else { return nil }
        if let stored = item.transformState { return stored.runtimeState }
        
        let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("（"), trimmed.hasSuffix("）"), trimmed.count > 2 else {
            return .truncated
        }
        let note = String(trimmed.dropFirst().dropLast())
        return FailureNote.all.contains(note) ? .failed : .truncated
    }
    
    private func restoreConversationIfEnabled() {
        guard keepsConversation else { return }
        let stored = conversationStore.load()
        guard !stored.isEmpty else { return }
        
        messages = stored.compactMap { item -> ChatMessage? in
            guard let role = ChatMessage.Role(rawValue: item.role) else { return nil }
            var parts: [MessagePart] = []
            if let file = item.generatedImageFile,
               let image = GeneratedImage.fromStoredFile(named: file, in: resultStore.imagesDirectory) {
                parts.append(.generatedImage(image))
            }
            if !item.text.isEmpty {
                parts.append(.text(item.text))
            }
            guard !parts.isEmpty else { return nil }
            return ChatMessage(
                role: role,
                parts: parts,
                hidden: item.hidden,
                transformSource: item.transformSource,
                transformActionId: item.transformActionId,
                transformState: Self.restoredTransformState(for: item),
                incomplete: item.incomplete ?? false
            )
        }
        Diagnostics.log("conversation: 已恢复 \(messages.count) 条消息")
        // 恢复出来的最近一张变换卡片仍可被 ⌘R / ⌘↩ 使用（来源 App 没保存，
        // 替换会按既有的「找不到来源 App」兜底处理）。
        adoptLatestTransformCardAsCurrent()
    }
    
    /// 删除已保存的对话（点「新对话」或关掉开关时调用）
    func discardSavedConversation() {
        conversationSaveTask?.cancel()
        conversationStore.delete()
    }
    
    /// 每次面板重新打开时调用（⌘2 / ⌘3 各自的开场由控制器决定）
    func prepareForNewOpening() {
        stopPronunciation()
        // 上一次语音还在录 / 还在收尾时，按 ⌘2 应该直接开始翻译，
        // 不能让那条语音过一会儿又自己发出来。
        if isListening || isTranscribing {
            cancelVoice()
        }
        // 上一轮语音刚识别完、还没发送的那一轮也清掉
        discardPendingVoiceRound()
        clearError()
        voiceError = nil
        context = nil
    }
    
    @discardableResult
    func send() -> Bool {
        stopPronunciation()
        // v5：生图已从主界面移除，输入框只走问答
        isImageMode = false
        
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isStreaming, !isGeneratingImage else { return false }
        guard let config = engineManager.selectedChatEngine else {
            setError("没有可用于对话的服务，请先在「设置 ▸ 服务」里添加并启用一个", action: .openEngineSettings)
            return false
        }
        
        // 这一轮已经发出去了：待确认标记作废，之后再也不需要取消清理
        pendingVoiceRound = nil
        input = ""
        clearError()
        // 落点必须在清掉上下文之前算：这一轮带没带选区，决定了回答能不能写回原处
        let replyTarget = makeReplyTarget()
        messages.append(userMessage(text: text, context: context))
        context = nil
        startStreaming(using: config, replyTarget: replyTarget)
        // 动作是临时形态：这条已经发出去了，下一条回到默认「问答」
        activeAction = .chat
        return true
    }
    
    /// 把选中内容拼进用户消息：图片作为独立片段，文本带个前缀标明来源
    private func userMessage(text: String, context: SelectionProvider.Capture?) -> ChatMessage {
        var parts: [MessagePart] = []
        
        if let image = context?.image {
            parts.append(.image(image))
        }
        if let selected = context?.text, !selected.isEmpty {
            let note = context?.truncated == true ? "（已截断）" : ""
            parts.append(.text("【选中内容\(note)】\n\(selected)\n\n"))
        }
        
        parts.append(.text(text))
        return ChatMessage(role: .user, parts: parts)
    }
    
    // MARK: - 按住说话
    
    /// 按下快捷键：立刻开录（用户已经在说话了），抓选中内容并行进行
    /// - Parameter captureSelection: 是否顺带抓取当前选中内容。
    ///   只有全局快捷键那条路径该传 true——从面板里点麦克风时，
    ///   焦点已经在 KoK 自己身上，抓到的会是输入框里的文字。
    func beginVoice(captureSelection: Bool = true) {
        guard !isListening, !isTranscribing else { return }
        
        // 连续两次按住说话：上一轮待确认的转写、上下文 chip、提示先清掉，
        // 这一轮不继承上一轮的任何东西（还原上一轮之前的输入 / 追问上下文）。
        discardPendingVoiceRound()
        voiceError = nil
        clearError()
        isTranscribing = false
        isListening = true
        voiceSecondsRemaining = VoiceCountdown.remainingSeconds(max: voiceMaxSeconds, elapsed: 0)
        wantsSelection = captureSelection
        // 这一轮不抓选区（面板里的麦克风）：来源 App 里有没有选区是未知的，
        // 上一轮留下的结论不能带过来
        if !captureSelection { captureHadSelection = nil }
        
        Diagnostics.log("voice: 按下  录音权限(麦克风=\(VoiceInputService.microphoneAuthorized) 语音=\(VoiceInputService.speechAuthorized))")
        
        // 首次使用会在这里弹系统权限对话框，所以录音启动是异步的；
        // endVoiceAndSend 会等这个任务结束再收尾。
        voiceStartTask?.cancel()
        voiceStartTask = Task { [weak self] in
            guard let self else { return }
            
            if self.voicePermissionCheck() {
                let granted = await self.voicePermissionRequest()
                // 等权限期间如果已经被取消（例如按 Esc / 关面板），不要再报错留下残留状态
                guard !Task.isCancelled else { return }
                guard VoiceInputService.permissionGranted(
                    microphone: granted.microphone,
                    speech: granted.speech
                ) else {
                    self.voiceError = granted.microphone
                        ? VoiceInputService.VoiceError.speechDenied.localizedDescription
                        : VoiceInputService.VoiceError.microphoneDenied.localizedDescription
                    self.isListening = false
                    self.voiceSecondsRemaining = nil
                    // 权限失败时把面板提到前台，否则错误只挂在一个没有焦点的浮层上
                    self.onNeedsForeground?()
                    return
                }
            }
            
            guard !Task.isCancelled else { return }
            
            // 把引擎/模型名作为识别提示词，改善「这个 API 的 error」这类中英混说
            let engineTerms = self.engineManager.providers.flatMap { provider in
                [provider.name] + provider.models.map(\.name)
            }
            var seenTerms = Set<String>()
            let hints = (VoiceDictionaryStore.shared.terms + engineTerms).filter {
                seenTerms.insert($0.lowercased()).inserted
            }
            
            do {
                try await self.voice.start(
                    localeIdentifier: self.engineManager.voiceLocale,
                    contextualStrings: Array(hints.prefix(24))
                )
                guard !Task.isCancelled else {
                    self.voice.cancel()
                    self.isListening = false
                    self.voiceSecondsRemaining = nil
                    return
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.voiceError = error.localizedDescription
                self.isListening = false
                self.voiceSecondsRemaining = nil
                self.onNeedsForeground?()
            }
        }
        
        // 倒计时：HUD 显示「还可说 Ns」（最后 10 秒变橙）。
        // 到了上限按当前设置结束这轮录音：直接发送，或把识别结果放进输入框等确认。
        voiceCountdownTask?.cancel()
        let startedAt = Date()
        voiceCountdownTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, self.isListening else { return }
                let remaining = VoiceCountdown.remainingSeconds(
                    max: self.voiceMaxSeconds,
                    elapsed: Date().timeIntervalSince(startedAt)
                )
                self.voiceSecondsRemaining = remaining
                if remaining <= 0 {
                    self.endVoiceAndSend(reason: .reachedLimit)
                    return
                }
            }
        }
    }
    
    /// 录音是怎么结束的：松开快捷键，还是到了时长上限
    enum VoiceEndReason {
        case released
        case reachedLimit
    }
    
    /// 松开快捷键：结束录音，带上抓到的选中内容；识别完成后按设置直接发送或放进输入框等确认。
    func endVoiceAndSend(reason: VoiceEndReason = .released) {
        guard isListening else { return }
        // 录音 → 收尾是同一个连续的「语音进行中」状态：
        // 先把 isTranscribing 置为 true，再把 isListening 置为 false，
        // 避免中途出现一帧 false/false 让全局 Esc 监听被误卸再重装。
        isTranscribing = true
        isListening = false
        voiceSecondsRemaining = nil
        voiceCountdownTask?.cancel()
        voiceCountdownTask = nil
        
        let shouldCapture = wantsSelection
        wantsSelection = false
        
        voiceFinalizeTask?.cancel()
        voiceFinalizeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isTranscribing = false
                self.voiceFinalizeTask = nil
            }
            
            // 等录音真正开始（可能刚才在弹权限对话框）
            await self.voiceStartTask?.value
            self.voiceStartTask = nil
            guard !Task.isCancelled else { return }
            
            // 启动阶段已经报过错（权限被拒、没有输入设备），就不要再覆盖成「没听清」
            guard self.voiceError == nil else {
                self.onNeedsForeground?()
                return
            }
            
            Diagnostics.log("voice: 松开  准备抓选中内容=\(shouldCapture)")
            
            // 抓选区和等最终转写并行，别让用户松手后再等两个串行的超时。
            async let capturedResult: SelectionProvider.Capture? = {
                guard shouldCapture else { return nil }
                // 松手后等一下再抓：让 ⌥ 彻底松开，
                // 否则合成出来的是 ⌥⌘C，很多 App 不认
                try? await Task.sleep(nanoseconds: 80_000_000)
                return await SelectionProvider.capture()
            }()
            async let spokenResult: String = self.voice.finish()
            
            let captured = await capturedResult
            let spoken = await spokenResult
            guard !Task.isCancelled else { return }
            
            self.stageVoiceResult(spoken: spoken, captured: captured, reachedLimit: reason == .reachedLimit)
        }
    }
    
    /// 语音识别完成后的落地（内部可见，单元测试直接调用）：
    /// - 抓到的选中内容 / 图片写进 context —— 面板上以 chip 显示，发出前能看到、能单独移除
    /// - 默认直接发送；关闭自动发送后，转写结果放进输入框，由用户确认后按 ↩ 发送
    /// - 到时长上限也走这条路径
    func stageVoiceResult(spoken: String, captured: SelectionProvider.Capture?, reachedLimit: Bool) {
        // 开新一轮之前，上一轮待确认的东西先清掉（正常流程 beginVoice 已做，这里兜底）
        discardPendingVoiceRound()
        let previousInput = input
        let previousContext = context
        var replacedContext = false
        
        if let captured {
            lastSourceApp = captured.sourceApp
            captureHadSelection = captured.text?.isEmpty == false
            if !captured.isEmpty {
                context = captured
                replacedContext = true
                Diagnostics.log("voice: 附带上下文  文本=\(captured.text?.count ?? 0)字  图片=\(captured.image != nil ? "有" : "无")")
            } else {
                Diagnostics.log("voice: 没有拿到上下文，只发语音指令")
            }
        } else {
            // 这一轮没有抓选区（面板里的麦克风）：来源 App 里有没有选区是未知的
            captureHadSelection = nil
        }
        
        // 记下这一轮语音之前的输入 / 上下文：取消这一轮时原样还回去
        pendingVoiceRound = PendingVoiceRound(
            previousInput: previousInput,
            previousContext: previousContext,
            replacedContext: replacedContext,
            stagedInput: ""
        )
        
        // 抓取已完成，现在可以安全地把面板提到前台
        onNeedsForeground?()
        
        let text = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            // 没识别到内容（包括到了 60 秒上限）：统一一句可行动的提示
            voiceError = "没听清，再按住说一次"
            requestFocus()
            return
        }
        
        // 语音不能静默覆盖用户正在写的草稿：已有内容时接在后面，由用户确认后发送。
        let hadDraft = !previousInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let combined = hadDraft
            ? previousInput + (previousInput.hasSuffix("\n") ? "" : "\n") + text
            : text
        pendingVoiceRound?.stagedInput = combined
        input = combined
        requestFocus()
        if hadDraft {
            showNotice("已接到草稿末尾，确认后按 ↩ 发送")
            return
        }
        if voiceAutoSendEnabled && !isStreaming && !isGeneratingImage {
            if send() {
                return
            }
        }
        if isStreaming || isGeneratingImage {
            showNotice("已识别，等当前回答结束后按 ↩ 发送")
            return
        }
        showNotice(reachedLimit
                   ? "已到 \(Int(voiceMaxSeconds)) 秒上限，识别结果已放进输入框，按 ↩ 发送"
                   : "已识别，可修改后按 ↩ 发送")
    }
    
    func removeContext() {
        context = nil
    }

    /// 截图工具栏直接把截图带回输入框：以这张图替换当前上下文。
    func attachScreenshot(_ image: ImageAttachment) {
        context = SelectionProvider.Capture(image: image, label: "截图")
        // 截图不告诉我们来源 App 里有没有选区；上一轮的结论作废
        captureHadSelection = nil
    }
    
    /// 只移除上下文里的图片（保留选中的文字）
    func removeContextImage() {
        guard var current = context, current.image != nil else { return }
        current.image = nil
        context = current.isEmpty ? nil : current
    }
    
    /// 只移除上下文里的文字（保留图片）
    func removeContextText() {
        guard var current = context, current.text != nil else { return }
        current.text = nil
        current.truncated = false
        if current.image == nil { current.label = nil }
        context = current.isEmpty ? nil : current
    }
    
    // MARK: - 附件预览
    
    func preview(_ image: ImageAttachment) {
        previewImage = image
    }
    
    func closePreview() {
        previewImage = nil
    }
    
    /// 取消当前录音 / 收尾（点按误判、用户改主意等），不留任何痕迹。
    /// 待确认的这一轮语音也一并清掉。
    func cancelVoice() {
        voice.cancel()
        isTranscribing = false
        isListening = false
        voiceSecondsRemaining = nil
        voiceCountdownTask?.cancel()
        voiceCountdownTask = nil
        voiceStartTask?.cancel()
        voiceStartTask = nil
        voiceFinalizeTask?.cancel()
        voiceFinalizeTask = nil
        wantsSelection = false
        discardPendingVoiceRound()
    }
    
    /// 面板关闭 / 按 Esc / 点 ✕ 等取消动作的统一出口：
    /// - 语音进行中（录音或收尾）→ 取消这次语音
    /// - 待确认的这一轮语音 → 清掉这一轮的转写、上下文 chip、顶部提示，
    ///   还原这一轮之前的输入与上下文；用户自己打的字和「追问」带进来的上下文不受影响
    func cancelVoiceSession() {
        if isListening || isTranscribing {
            cancelVoice()
        } else {
            discardPendingVoiceRound()
        }
    }
    
    /// 撤销「待确认的这一轮语音」。没有待确认的语音时是空操作——
    /// 不会动用户自己打的字，也不会动从翻译卡片「追问」带进来的上下文。
    private func discardPendingVoiceRound() {
        guard let round = pendingVoiceRound else { return }
        pendingVoiceRound = nil
        // 只在用户还没动过这轮转写时回滚；已经改过的草稿必须原样保留。
        if input == round.stagedInput {
            input = round.previousInput
        }
        if round.replacedContext {
            context = round.previousContext
        }
        clearNotice()
        voiceError = nil
    }
    
    /// 清掉顶部提示（以及它自己的自动消失任务）
    private func clearNotice() {
        noticeTask?.cancel()
        noticeTask = nil
        notice = nil
    }
    
    /// 从翻译面板追问：把原文 + 译文作为上下文带进来，用户接着打字即可
    func followUp(source: String, translated: String) {
        context = SelectionProvider.Capture(
            text: "【原文】\n\(source)\n\n【译文】\n\(translated)",
            label: "原文 + 译文"
        )
        onNeedsForeground?()
    }
    
    // MARK: - 生图
    
    /// 生图：输入是提示词，上下文里的图片（截图/复制）作为参考图。
    /// 生成结果作为 assistant 消息里的 generatedImage 展示。
    func sendImagePrompt() {
        guard Self.imageGenerationEnabled else { return }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isGeneratingImage, !isStreaming else { return }
        
        input = ""
        let reference = context?.image
        context = nil
        generateImage(prompt: text, reference: reference)
    }
    
    /// 生图的完整入口：校验 → 用户消息（含参考图）→ 占位消息 → 真正执行。
    /// `sendImagePrompt` 与「重试」共用。
    private func generateImage(prompt: String, reference: ImageAttachment?) {
        guard Self.imageGenerationEnabled else { return }
        let manager = engineManager
        guard !manager.imageGenAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            setError("还没有配置生图服务：设置 ▸ 通用 ▸ 生图，填入 API Key", action: nil)
            return
        }
        
        var parts: [MessagePart] = []
        if let image = reference { parts.append(.image(image)) }
        parts.append(.text(prompt))
        messages.append(ChatMessage(role: .user, parts: parts))
        messages.append(ChatMessage(role: .assistant, content: ""))
        let placeholderId = messages[messages.count - 1].id
        
        startImageGeneration(prompt: prompt, reference: reference, placeholderId: placeholderId, manager: manager)
    }
    
    /// 真正执行生图（手动 sendImagePrompt 与「重试」共用）。结果贴到 placeholderId 上。
    private func startImageGeneration(
        prompt: String,
        reference: ImageAttachment?,
        placeholderId: UUID,
        manager: EngineManager
    ) {
        guard Self.imageGenerationEnabled else { return }
        clearError()
        isGeneratingImage = true
        retryable = .imagePrompt(text: prompt, reference: reference)
        
        imageGenTask?.cancel()
        imageGenTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await ImageGenerationService().generate(
                    prompt: prompt,
                    reference: reference,
                    url: manager.imageGenURL,
                    apiKey: manager.imageGenAPIKey,
                    model: manager.imageGenModel,
                    size: self.imageSize.sizeParam
                )
                guard !Task.isCancelled else { return }
                self.attachGeneratedImage(result, to: placeholderId, prompt: prompt)
                self.retryable = nil
            } catch {
                if !Task.isCancelled {
                    self.setError("生图失败：\(error.localizedDescription)", action: nil)
                    // 占位消息还没内容：撤掉，别留一个空的「正在生成图片…」
                    self.discardEmptyPlaceholder(placeholderId)
                }
            }
            self.isGeneratingImage = false
        }
    }
    
    /// 把生成结果贴到占位消息上；占位已被清掉时单独发一条
    private func attachGeneratedImage(_ image: GeneratedImage, to id: UUID, prompt: String) {
        if let index = messages.firstIndex(where: { $0.id == id }) {
            messages[index].parts.append(.generatedImage(image))
        } else {
            messages.append(ChatMessage(role: .assistant, parts: [.generatedImage(image)]))
        }
        addResult(
            kind: .image,
            source: prompt,
            output: "",
            engine: engineManager.imageGenModel,
            imageFile: image.fileURL.lastPathComponent
        )
        Diagnostics.log("imagegen: 图片已贴到消息  \(image.dimensionText) \(image.sizeText)")
    }
    
    func regenerate() {
        guard !isStreaming, let config = engineManager.selectedChatEngine else { return }
        // 重新生成的还是同一轮的回答：落点跟原来那条一样
        let inheritedTarget = messages.last?.replyTarget
        if messages.last?.role == .assistant { messages.removeLast() }
        guard messages.contains(where: { $0.role == .user }) else { return }
        
        clearError()
        startStreaming(using: config, replyTarget: inheritedTarget)
    }
    
    // MARK: - 重试（按失败类型回到正确的入口，而不是一律走对话引擎）
    
    /// 最近一次失败的可重试操作。错误条的「重试」据此分发。
    private enum Retryable {
        case transform(text: String, action: ChatAction)
        case chat
        case imagePrompt(text: String, reference: ImageAttachment?)
    }
    private var retryable: Retryable?
    
    func retry() {
        let op = retryable
        retryable = nil
        clearError()
        switch op {
        case .transform(let text, let action):
            runTransform(text: text, action: action)
        case .imagePrompt(let text, let reference):
            isImageMode = true
            generateImage(prompt: text, reference: reference)
        case .chat:
            regenerate()
        case nil:
            // 没有可重试的操作就什么都不做：别退化成 regenerate() 拿别的消息去发请求
            break
        }
    }
    
    func stop() {
        // 停止翻译要留住已经流出的半截译文（标「已中止」），
        // 不能再像以前那样整张卡连同内容一起删掉。
        settleRunningTransformCard()
        
        // 问答同理：已经出来的半截回答标成不完整
        if let id = runningChatMessageId {
            markChatIncomplete(id)
            runningChatMessageId = nil
        }
        // 手动停止是「这次到此为止」：上一轮失败留下的重试记录不能留着，
        // 否则之后若走到 retry()，会重跑一段更早的原文
        retryable = nil
        streamTask?.cancel()
        streamTask = nil
        imageGenTask?.cancel()
        imageGenTask = nil
        pendingGenerated = nil
        pendingForId = nil
        streamFinished = false
        isStreaming = false
        isGeneratingImage = false
    }
    
    func clear() {
        // 「新对话」以前会无声删掉整段对话；现在保留一份短时快照，误触后可以直接收回。
        // 开始下一轮时 $messages 的监听会立即作废这份快照，避免「撤销」吞掉新内容。
        cancelVoiceSession()
        stop()
        stopPronunciation()

        if !messages.isEmpty {
            conversationClearSnapshot = ConversationClearSnapshot(
                messages: messages,
                input: input,
                context: context,
                currentTransformCardId: currentTransformCardId,
                activeAction: activeAction
            )
            conversationClearUndoTask?.cancel()
            canUndoConversationClear = true
            conversationClearUndoTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard !Task.isCancelled else { return }
                self?.finalizeConversationClearUndo()
            }
        }

        messages.removeAll()
        input = ""
        context = nil
        captureHadSelection = nil
        currentTransformCardId = nil
        clearError()
        retryable = nil
        clearNotice()
        discardSavedConversation()
    }

    /// 收回刚才的「新对话」。只允许在还没有开始下一轮之前使用。
    func undoConversationClear() {
        guard let snapshot = conversationClearSnapshot, messages.isEmpty else {
            finalizeConversationClearUndo()
            return
        }
        conversationClearSnapshot = nil
        conversationClearUndoTask?.cancel()
        conversationClearUndoTask = nil
        canUndoConversationClear = false
        let currentDraft = input
        messages = snapshot.messages
        // 撤销后用户如果已经写下了新的草稿，不能为了恢复旧草稿把它覆盖掉。
        input = currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? snapshot.input
            : currentDraft
        context = snapshot.context
        currentTransformCardId = snapshot.currentTransformCardId
        activeAction = snapshot.activeAction
        scheduleConversationSave()
        KOKAccessibility.announce("已恢复刚才的对话")
    }

    private func finalizeConversationClearUndo() {
        conversationClearUndoTask?.cancel()
        conversationClearUndoTask = nil
        conversationClearSnapshot = nil
        if canUndoConversationClear {
            canUndoConversationClear = false
        }
    }

    /// 只写剪贴板，不触发全局提示。主面板里的行内按钮有自己的就地反馈。
    @discardableResult
    func copyToPasteboard(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let pasteboard = self.pasteboard
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    func copy(_ text: String) {
        guard !text.isEmpty else { return }

        let wrote = copyToPasteboard(text)
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        guard wrote else {
            copyFeedback = false
            showNotice("复制失败：剪贴板暂时不可用")
            return
        }

        copyFeedback = true
        KOKAccessibility.announce("已复制")
        copyFeedbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.copyFeedback = false
        }
    }
    
    // MARK: - 朗读（发音）

    /// 点同一个按钮两次是「停」，换一个按钮是「停掉旧的、读新的」。
    /// 同一个位置如果文字已经变了（例如还在流式的译文），也当作新内容重读。
    @discardableResult
    func togglePronunciation(
        text: String,
        language: String,
        slot: PronunciationSlot
    ) -> PronunciationOutcome {
        guard let payload = PronunciationText.prepare(text) else { return .empty }

        if speakingPronunciation == slot, pronunciationText == payload.text {
            stopPronunciation()
            return .stopped
        }

        stopPronunciation()
        let token = UUID()
        pronunciationToken = token
        pronunciationText = payload.text
        speakingPronunciation = slot
        guard speech.speak(id: token, text: payload.text, language: language) else {
            pronunciationToken = nil
            pronunciationText = nil
            speakingPronunciation = nil
            return .unavailable
        }
        return .started(truncated: payload.wasTruncated)
    }

    /// 停止当前朗读。没有在朗读时是空操作，不会去碰朗读引擎。
    func stopPronunciation() {
        guard pronunciationToken != nil || speakingPronunciation != nil else { return }
        // 先作废旧 token：引擎随后发来的 didCancel 不能影响下一次朗读。
        pronunciationToken = nil
        pronunciationText = nil
        speakingPronunciation = nil
        speech.stop()
    }

    private func speechDidFinish(_ id: UUID) {
        guard pronunciationToken == id else { return }
        pronunciationToken = nil
        pronunciationText = nil
        speakingPronunciation = nil
    }

    /// 朗读卡片的原文。译文还在流式输出时也可以先听原文。
    @discardableResult
    func pronounceSource(of message: ChatMessage) -> PronunciationOutcome {
        guard let source = message.transformSource else { return .empty }
        return togglePronunciation(
            text: source,
            language: PronunciationLanguage.sourceLanguage(for: source),
            slot: .source(message.id)
        )
    }

    /// 朗读卡片的结果。翻译卡片按目标语言选声音，总结 / 润色等按结果文字本身判断。
    @discardableResult
    func pronounceResult(of message: ChatMessage) -> PronunciationOutcome {
        guard message.transformSource != nil, message.transformState != .failed else { return .empty }
        let language: String
        if message.transformAction == .translate, let source = message.transformSource {
            language = PronunciationLanguage.resultLanguage(
                sourceText: source,
                direction: direction
            )
        } else {
            language = PronunciationLanguage.sourceLanguage(for: message.content)
        }
        return togglePronunciation(
            text: message.content,
            language: language,
            slot: .result(message.id)
        )
    }

    /// 全局快捷键「朗读选中文字」。同一段文字再按一次会停止；换了文字就直接读新的。
    @discardableResult
    func pronounceSelection(_ text: String) -> PronunciationOutcome {
        togglePronunciation(
            text: text,
            language: PronunciationLanguage.sourceLanguage(for: text),
            slot: .selection
        )
    }

    /// 卡片按钮的反馈：正常开始时不打扰，截断 / 没有声音 / 空内容要明确说明。
    func presentPronunciationOutcome(_ outcome: PronunciationOutcome) {
        switch outcome {
        case .started(let truncated):
            if truncated {
                showNotice("内容较长，只朗读前 \(PronunciationText.maxCharacters) 字")
            }
        case .unavailable:
            showNotice("这台 Mac 没有可用的朗读声音")
        case .empty:
            showNotice("没有可朗读的内容")
        case .stopped:
            break
        }
    }

    // MARK: - 流式
    
    /// 看门狗：这么久没收到任何新内容就认为请求已经死了。
    /// 机器睡眠/换网之后 socket 可能悄悄失效，请求会一直挂着不报错——
    /// 结果是面板永远停在「Thinking…」、发送按钮永久禁用（实测遇到过）。
    ///
    /// 写成实例属性（而不是 static let）是为了能在测试里调短，否则一个用例要等 90 秒。
    var stallTimeout: TimeInterval = 90
    /// 最近一次收到流内容的时间
    private var lastStreamActivity = Date()
    
    private func startStreaming(using config: EngineConfig, replyTarget: ChatMessage.ReplyTarget? = nil) {
        // 先组装请求再插入占位消息，否则空回答也会被发给模型
        let payload = buildPayload()
        messages.append(ChatMessage(role: .assistant, parts: [.text("")], replyTarget: replyTarget))
        let placeholderId = messages[messages.count - 1].id
        runningChatMessageId = placeholderId
        isStreaming = true
        streamFinished = false
        lastStreamActivity = Date()
        let streamId = UUID()
        activeStreamId = streamId
        let startedAt = Date()
        // 新的提问开始，上一轮失败留下的重试记录不再适用
        retryable = nil

        // 参考图取上下文里最近的一张（刚发出的用户消息里若有图，就是它）
        let reference = latestReferenceImage()

        // 看门狗：定期检查有没有新内容，卡住就中止并给出可重试的错误
        let watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, let self else { return }
                guard self.isStreaming, self.activeStreamId == streamId else { return }
                let idle = Date().timeIntervalSince(self.lastStreamActivity)
                guard idle > self.stallTimeout else { continue }
                Diagnostics.log("stream: 看门狗超时 \(Int(idle))s 无响应，中止本次请求")
                // 同上：连接可能已经死了，清空连接池
                LLMClient.resetConnections()
                self.setError(
                    "模型服务 \(Int(self.stallTimeout)) 秒没有响应，已中止这次请求。可以点「重试」，或换个服务。",
                    action: .retry
                )
                // 已经流出半截内容：这条回答不完整（与变换路径的 markTransformFailed 对齐）。
                // 不标的话，取消后的收尾会把它按完整回答落盘。
                if !self.content(of: placeholderId).isEmpty {
                    self.markChatIncomplete(placeholderId)
                }
                // 「重试」要重试这次提问
                self.retryable = .chat
                self.recordUsage(.askFailed, since: startedAt)
                self.streamTask?.cancel()
                return
            }
        }

        streamTask = Task { [weak self] in
            defer { watchdog.cancel() }
            guard let self else { return }
            var received = false
            var buffer = ""
            var flushedLength = 0
            var generationStarted = false

            do {
                let chunks: AsyncThrowingStream<String, Error>
                if let provider = chatStreamProvider {
                    chunks = provider(config, payload)
                } else {
                    chunks = self.service.stream(messages: payload, using: config)
                }
                
                for try await chunk in chunks {
                    if Task.isCancelled { break }
                    received = true
                    self.lastStreamActivity = Date()

                    // v5：生图路由关闭时，模型输出什么就显示什么，
                    // 不再解析标记块，也不再把「画一张…」偷偷送去生图。
                    guard Self.imageGenerationEnabled else {
                        self.append(chunk, to: placeholderId)
                        continue
                    }

                    buffer += chunk

                    // 展示部分：把标记块从流里剥掉，只吐出干净文字
                    let visible = ImageGenIntentMarker.visiblePrefix(buffer)
                    if visible.count > flushedLength {
                        self.append(String(visible.dropFirst(flushedLength)), to: placeholderId)
                        flushedLength = visible.count
                    }

                    // 标记在开头且已闭合 → 立刻开始生图，文字继续流
                    if !generationStarted, let raw = ImageGenIntentMarker.promptIfClosed(buffer) {
                        generationStarted = true
                        let prompt = self.resolveImagePrompt(raw, fallbackUserText: self.lastUserText())
                        Diagnostics.log("auto-gen: 标记命中（流中）  提示词=\(prompt.prefix(80))")
                        self.startAutoGeneration(
                            prompt: prompt,
                            placeholderId: placeholderId,
                            reference: reference
                        )
                    }
                }

                if Self.imageGenerationEnabled {
                    // 兜底 1：标记没在开头（模型先说了一句话才给标记），流结束后全文再找一遍
                    if !generationStarted, let result = ImageGenIntentMarker.extractFull(buffer) {
                        generationStarted = true
                        self.replacePlaceholderText(result.clean, placeholderId: placeholderId)
                        let prompt = self.resolveImagePrompt(result.prompt, fallbackUserText: self.lastUserText())
                        Diagnostics.log("auto-gen: 标记命中（流后兜底）  提示词=\(prompt.prefix(80))")
                        self.startAutoGeneration(
                            prompt: prompt,
                            placeholderId: placeholderId,
                            reference: reference
                        )
                    }

                    // 兜底 2：模型输出了一个没闭合/写错的标记，整段文字被剥掉没显示出来 → 原样恢复
                    if !generationStarted,
                       let index = self.messages.firstIndex(where: { $0.id == placeholderId }),
                       self.messages[index].content.isEmpty, !buffer.isEmpty {
                        self.replacePlaceholderText(
                            buffer.trimmingCharacters(in: .whitespacesAndNewlines),
                            placeholderId: placeholderId
                        )
                    }
                }

                guard self.activeStreamId == streamId else {
                    // 这条流已被新请求取代：别留一个空占位在时间线上
                    self.discardEmptyPlaceholder(placeholderId)
                    return
                }
                self.isStreaming = false
                if !received, !Task.isCancelled {
                    self.setError(ServiceError.emptyResponse(config.name).localizedDescription, action: .retry)
                    self.retryable = .chat
                    self.discardEmptyPlaceholder(placeholderId)
                    self.recordUsage(.askFailed, since: startedAt)
                } else if !Task.isCancelled {
                    // 只有真正收到内容、正常完成的收尾才清掉重试记录。
                    // 空响应刚设的 .chat、看门狗取消时刚设的 .chat 都不能抹——
                    // 否则错误条上还写着「重试」，点下去却无重试可做（空按钮）。
                    self.retryable = nil
                    self.recordUsage(.askCompleted, since: startedAt)
                }
                self.streamFinished = true
                self.flushPendingIfReady()
                self.runningChatMessageId = nil
                // 收尾不会再改 messages，$messages 的防抖不会自己落盘；补一次
                self.scheduleConversationSave()
            } catch {
                guard self.activeStreamId == streamId else {
                    self.discardEmptyPlaceholder(placeholderId)
                    return
                }
                self.isStreaming = false
                self.discardEmptyPlaceholder(placeholderId)
                if !Task.isCancelled {
                    let needsSettings = (error as? ServiceError)?.needsEngineSettings == true
                    self.setError(error.localizedDescription, action: needsSettings ? .openEngineSettings : .retry)
                    self.retryable = .chat
                    // 已经出了一部分内容才断：这条回答不完整
                    if received { self.markChatIncomplete(placeholderId) }
                    self.recordUsage(.askFailed, since: startedAt)
                }
                self.streamFinished = true
                self.flushPendingIfReady()
                self.runningChatMessageId = nil
                self.scheduleConversationSave()
            }
        }
    }

    // MARK: - 自动路由生图

    /// 把模型给的原始提示词清洗成最终提示词；
    /// 模型把示例里的占位文案原样抄回来时，退回用户的原话。
    private func resolveImagePrompt(_ raw: String?, fallbackUserText: String) -> String {
        let fallback = fallbackUserText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw else { return fallback }
        let prompt = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !prompt.contains("写在这里"), prompt.count <= 4000 else {
            return fallback
        }
        return prompt
    }

    private func lastUserText() -> String {
        messages.last(where: { $0.role == .user })?.content ?? ""
    }

    /// 上下文里最近的一张输入图（发给生图服务当参考图）
    private func latestReferenceImage() -> ImageAttachment? {
        for message in messages.reversed() {
            for part in message.parts.reversed() {
                if case .image(let image) = part { return image }
            }
        }
        return nil
    }

    /// 自动路由触发的生图：结果先挂到 pending，等流结束再贴到占位消息上
    /// （保证「文字在前、图片在后」的顺序不会被并发打乱）
    private func startAutoGeneration(prompt: String, placeholderId: UUID, reference: ImageAttachment?) {
        guard Self.imageGenerationEnabled else { return }
        let manager = engineManager
        guard !manager.imageGenAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            setError("模型想生成图片，但还没有配置生图服务：设置 ▸ 通用 ▸ 生图，填入 API Key", action: nil)
            return
        }

        isGeneratingImage = true
        imageGenTask?.cancel()
        imageGenTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await ImageGenerationService().generate(
                    prompt: prompt,
                    reference: reference,
                    url: manager.imageGenURL,
                    apiKey: manager.imageGenAPIKey,
                    model: manager.imageGenModel,
                    size: self.imageSize.sizeParam
                )
                self.pendingGenerated = result
                self.pendingForId = placeholderId
                self.pendingImagePrompt = prompt
                self.flushPendingIfReady()
            } catch {
                if !Task.isCancelled {
                    self.setError("生图失败：\(error.localizedDescription)", action: nil)
                }
            }
            self.isGeneratingImage = false
        }
    }

    /// 流结束后把挂着的生成结果贴到消息上；占位消息已被移除时单独发一条
    private func flushPendingIfReady() {
        guard streamFinished, let image = pendingGenerated, let id = pendingForId else { return }
        pendingGenerated = nil
        pendingForId = nil
        if let index = messages.firstIndex(where: { $0.id == id }) {
            messages[index].parts.append(.generatedImage(image))
        } else {
            messages.append(ChatMessage(role: .assistant, parts: [.generatedImage(image)]))
        }
        addResult(
            kind: .image,
            source: pendingImagePrompt ?? "",
            output: "",
            engine: engineManager.imageGenModel,
            imageFile: image.fileURL.lastPathComponent
        )
        pendingImagePrompt = nil
        Diagnostics.log("auto-gen: 图片已贴到消息  \(image.dimensionText) \(image.sizeText)")
    }

    private func replacePlaceholderText(_ text: String, placeholderId: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == placeholderId }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        messages[index].parts = trimmed.isEmpty ? [] : [.text(trimmed)]
    }
    
    private func append(_ chunk: String, to id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].appendText(chunk)
    }
    
    private func discardEmptyPlaceholder(_ id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }),
              messages[index].content.isEmpty
        else { return }
        messages.remove(at: index)
    }
    
    /// 当前动作对应的系统提示词。
    /// 问答用设置里的对话提示词（生图服务可用时附加路由规则）；
    /// 总结 / 润色用动作自带的提示词。
    private func activeSystemPrompt() -> String {
        var prompt: String
        if activeAction == .chat {
            prompt = engineManager.chatSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            // 生图服务可用时才附加路由规则，避免没有生图 Key 时模型白打标记
            if Self.imageGenerationEnabled,
               !engineManager.imageGenAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                prompt = prompt.isEmpty
                    ? ImageGenIntentMarker.routingInstruction
                    : prompt + "\n\n" + ImageGenIntentMarker.routingInstruction
            }
        } else {
            prompt = activeAction.systemPrompt
        }
        // 术语表对问答、总结、润色同样生效：同一个专有名词在所有入口写法一致。
        if let glossary = VoiceDictionaryStore.shared.promptBlock() {
            prompt = prompt.isEmpty ? glossary : prompt + "\n\n" + glossary
        }
        return prompt
    }
    
    /// 请求体 = 动作提示词 + 最近若干轮，且保证以 user 开头。
    /// 内部可见：单元测试用它验证「不完整的回答不会带进下一次请求」。
    func buildPayload() -> [ChatMessage] {
        var payload: [ChatMessage] = []
        
        let systemPrompt = activeSystemPrompt().trimmingCharacters(in: .whitespacesAndNewlines)
        if !systemPrompt.isEmpty {
            payload.append(ChatMessage(role: .system, content: systemPrompt))
        }
        
        // 不完整的回答不带进上下文：把半截内容当完整答案发给模型会误导它
        var recent: [ChatMessage] = messages.suffix(maxContextMessages).filter { !$0.incomplete }
        while let first = recent.first, first.role != .user {
            recent.removeFirst()
        }
        payload.append(contentsOf: recent)
        
        return payload
    }
}
