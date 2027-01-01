//
//  ChatPanelController.swift
//  KoK
//
//  统一面板的窗口控制器。
//
//  v5 的两个入口，同一个面板：
//  - ⌘2 → 抓取选中内容，立即翻译（唯一的零输入主动作）
//  - ⌘3 → 点按打开提问；按住说话（同一个键的点按/按住语义）
//
//  高度随形态切换：翻译卡片紧凑，语音是 HUD，提问再展开。
//

import AppKit
import SwiftUI
import Combine

extension ChatViewModel {
    /// 读译文时首个文本键与「继续问」走相同的上下文路径；不发送未完成的译文。
    func beginTypedQuestion() {
        guard activeAction == .translate else { return }
        if !isStreaming, let card = displayedMessages.last, card.transformState == nil,
           card.canCopyContent, card.transformSource != nil {
            askAboutCurrentCard()
        } else {
            noteRoundWithoutCapture()
            activeAction = .chat
            requestFocus()
        }
    }
}

@MainActor
final class ChatPanelController: PanelController {
    static let shared = ChatPanelController()
    
    let viewModel: ChatViewModel
    
    /// 「去设置」：由 AppDelegate 注入（测试 target 不含 KoKApp.swift，不能直接引用 AppDelegate）
    var onOpenSettings: ((SettingsTab) -> Void)?
    
    override var preferredWidth: CGFloat { 460 }
    override var persistenceKey: String { "chat" }
    override var wantsSizePersistence: Bool { true }
    override var preferredHeight: CGFloat { 420 }
    override var minimumSize: NSSize { NSSize(width: 360, height: Self.readingMinimum) }
    override var maximumSize: NSSize { NSSize(width: 1000, height: 1000) }
    
    /// 翻译卡片只需要一张紧凑的卡；语音聆听再收成 HUD；提问/追问展开。
    private static let compactHeight: CGFloat = 220
    private static let voiceHeight: CGFloat = 320
    private static let conversationHeight: CGFloat = 420
    private static let readingMinimum: CGFloat = 168
    private var translationHeightTask: Task<Void, Never>?
    private var manuallySizedTranslation = false
    /// 新翻译还在抓选区、旧卡片仍留在视图里时，先不要把旧内容的高度算到下一次面板上。
    private var isPreparingTransform = false
    /// 用户手动拉高过的会话高度：语音 / 翻译往返后要能回到它，而不是被程序化尺寸覆盖。
    private var conversationHeightFloor: CGFloat = 0
    private var conversationWidth: CGFloat = 460
    private var cancellables = Set<AnyCancellable>()
    
    /// 点按与按住的分界。快速点按通常 50–150ms，刻意按住一般超过 250ms。
    private static let holdThreshold: TimeInterval = 0.18
    
    /// 「刚过阈值就松手」的宽限：录了不到这么久且没识别到内容，按慢速点按处理
    private static let slowTapGrace: TimeInterval = 0.5
    
    private var holdTask: Task<Void, Never>?
    private let selectionOutline = SelectionOutline()
    private let selections: PointedSelection?
    private var tapTask: Task<Void, Never>?
    private var questionAreaTask: Task<Void, Never>?
    private var holdingFn = false
    var hasPendingChatPress: Bool { holdingFn || holdTask != nil || tapTask != nil }
    private var isHolding = false

    /// 截图复制成功后，恢复原剪贴板的入口只在状态栏菜单里临时保留，不弹提示。
    private static let screenshotClipboardRestoreLifetime: TimeInterval = 30

    private struct PendingScreenshotClipboardRestore {
        let snapshot: ClipboardSnapshot
        let ticket: ClipboardImageProvenance.Ticket
        let expiresAt: Date
    }

    private var pendingScreenshotClipboardRestore: PendingScreenshotClipboardRestore?
    private var screenshotClipboardRestoreCleanupTask: Task<Void, Never>?

    /// 语音进行期间临时装的全局 Esc 监听（此时面板不抢焦点，本地监听收不到 Esc）
    private let voiceEscapeMonitor: VoiceEscapeMonitor
    /// 朗读快捷键抓选区进行中时忽略重复触发，避免同一段文字被连读两遍。
    private var isCapturingPronunciation = false
    
    override init() {
        self.viewModel = ChatViewModel()
        self.selections = .shared
        self.voiceEscapeMonitor = VoiceEscapeMonitor()
        super.init()
        setupPanel()
    }
    
    /// 测试用：注入假语音 / 假全局 Esc 监听，只装控制器对 viewModel 的接线。
    /// 不创建真实面板、不显示窗口，也不安装任何系统全局监听。
    init(viewModel: ChatViewModel, voiceEscapeMonitor: VoiceEscapeMonitor, selections: PointedSelection? = nil) {
        self.selections = selections
        self.viewModel = viewModel
        self.voiceEscapeMonitor = voiceEscapeMonitor
        super.init()
        bindViewModel()
    }
    
    private func setupPanel() {
        makePanel()
        
        var contentView = ChatView(viewModel: viewModel)
        contentView.onDismiss = { [weak self] in
            self?.hideWindow()
        }
        contentView.onTranslationHeightChange = { [weak self] id, height in
            self?.scheduleTranslationHeight(id: id, measured: height)
        }
        installContent(contentView)
        bindViewModel()
        if let restored = Self.restoredSize(for: persistenceKey) {
            conversationHeightFloor = min(maximumSize.height, max(Self.conversationHeight, restored.height))
            conversationWidth = min(maximumSize.width, max(minimumSize.width, restored.width))
        }
    }

    override func userDidResizePanel() {
        guard viewModel.activeAction != .translate else {
            manuallySizedTranslation = true
            translationHeightTask?.cancel()
            return
        }
        conversationWidth = panel?.frame.width ?? preferredWidth
        super.userDidResizePanel()
        conversationHeightFloor = max(Self.conversationHeight, panel?.frame.height ?? 0)
    }
    
    /// 控制器对 viewModel 的接线：面板回调、快捷键、语音状态 → 全局 Esc 监听。
    private func bindViewModel() {
        viewModel.onNeedsForeground = { [weak self] in
            // 抓取阶段结束后再显示并激活面板：
            // 显示早了会被截进图里，激活早了会抢走原 App 的焦点
            guard let self else { return }
            // 抓取失败、没有进入新一轮流式时，解除对旧卡片的增长抑制。
            if !self.viewModel.isStreaming { self.isPreparingTransform = false }
            self.showWindow(activate: true)
            self.viewModel.requestFocus()
        }
        
        viewModel.onRequestHide = { [weak self] in
            self?.hideWindow()
        }
        
        if panel != nil {
            viewModel.$context.map { $0?.screenRect }.removeDuplicates()
                .sink { [weak self] area in self?.selectionOutline.show(area) }
                .store(in: &cancellables)
        }

        viewModel.onSelectArea = { [weak self] in self?.addSelectedArea() }

        viewModel.onOpenSettings = { [weak self] tab in
            self?.onOpenSettings?(tab)
        }
        
        // Esc：录音中先取消录音；有图片预览先关预览；否则收面板。
        // 待确认的那一轮语音由 hideWindow() 统一清理。
        onEscape = { [weak self] in
            guard let self else { return }
            if self.viewModel.isListening || self.viewModel.isTranscribing {
                self.viewModel.cancelVoice()
                self.hideWindow()
            } else if self.viewModel.previewImage != nil {
                self.viewModel.closePreview()
            } else {
                self.hideWindow()
            }
        }
        
        onKeyDown = { [weak self] event in
            self?.handlePanelShortcut(event) ?? false
        }
        
        // 从翻译卡片开始打字 / 进入提问时，把面板展开到对话高度；
        // 已经更大的用户尺寸则保留。
        viewModel.$activeAction
            .dropFirst()
            .sink { [weak self] action in
                guard action == .chat else { return }
                self?.resizeForConversation()
            }
            .store(in: &cancellables)
        
        // 语音结束后从 HUD 展开成对话面板：识别结果已经放进输入框（关闭自动发送时等用户确认），
        // 或者已经带着用户消息发出去。
        viewModel.$isTranscribing
            .dropFirst()
            .sink { [weak self] transcribing in
                guard !transcribing, let self else { return }
                guard self.viewModel.messages.contains(where: { $0.role == .user }) || !self.viewModel.input.isEmpty else { return }
                self.resizeForConversation()
            }
            .store(in: &cancellables)

        // 重译、切换方向及历史重译不一定经过全局快捷键，也必须重置上一张长卡片的高度。
        viewModel.$currentTransformCardId
            .dropFirst()
            .sink { [weak self] cardID in
                guard let self, let cardID, self.viewModel.activeAction == .translate else { return }
                self.translationHeightTask?.cancel()
                self.manuallySizedTranslation = false
                // @Published 的 willSet 里同步改窗口会重入旧卡片布局，下一张可能漏测。
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.viewModel.currentTransformCardId == cardID,
                          self.viewModel.activeAction == .translate, self.viewModel.isStreaming,
                          !self.manuallySizedTranslation else { return }
                    self.setPanelHeight(Self.compactHeight)
                }
            }
            .store(in: &cancellables)

        viewModel.$isStreaming
            .dropFirst()
            .sink { [weak self] streaming in
                // 新内容开始流式后，旧卡片已被替换；本轮结束后可以重新按内容长高。
                if streaming { self?.isPreparingTransform = false }
            }
            .store(in: &cancellables)
        
        // 语音进行期间（录音 / 收尾）临时装全局 Esc 监听：这段时间面板不抢焦点，
        // 本地 keyDown 监听收不到按键，Esc 会落到原来的 App 上。
        //
        // 注意：@Published 在 willSet 阶段发值，sink 里如果再去读 viewModel 的属性
        // 拿到的还是旧值。这里必须直接用发布者发出来的「新值」判断。
        viewModel.$isListening
            .combineLatest(viewModel.$isTranscribing, viewModel.$checkingSelection)
            .map { $0.0 || $0.1 || $0.2 }
            .removeDuplicates()
            .sink { [weak self] active in self?.syncVoiceEscapeMonitor(active: active) }
            .store(in: &cancellables)
    }
    
    /// 按「语音是否进行中」开/关全局 Esc 监听。
    /// active 来自 Combine 发出来的新值；已经处于目标状态时不重复安装 / 卸载。
    private func syncVoiceEscapeMonitor(active: Bool) {
        if active {
            guard !voiceEscapeMonitor.isMonitoring else { return }
            voiceEscapeMonitor.start { [weak self] in
                guard let self else { return }
                // Esc：取消这次语音，不发送、不留痕迹
                self.viewModel.cancelVoiceSession()
                self.hideWindow()
            }
        } else {
            voiceEscapeMonitor.stop()
        }
    }
    
    /// 面板关闭（点击外部、Esc、✕、新的 ⌘2 让位）都要经过这里：
    /// - 语音进行中：取消这次语音，监听随之卸掉
    /// - 待确认的一轮语音：清掉这一轮的转写 / 上下文 chip / 顶部提示
    /// 用户自己打的字、从翻译卡片「追问」带进来的上下文不受影响。
    override func hideWindow() {
        questionAreaTask?.cancel()
        cancelChatPress()
        selectionOutline.hide()
        viewModel.cancelVoiceSession()
        viewModel.resetShortcutSelection()
        // 面板收起后不再出声；这句话由本地朗读按钮 / 全局快捷键触发。
        viewModel.stopPronunciation()
        super.hideWindow()
    }
    
    // MARK: - 高度
    
    func resizeForTranslation() {
        translationHeightTask?.cancel()
        manuallySizedTranslation = false
        if let panel {
            var frame = panel.frame
            frame.origin.y = frame.maxY - Self.compactHeight
            frame.size = NSSize(width: 480, height: Self.compactHeight)
            panel.setFrame(frame, display: true)
        }
    }

    /// 测量整张卡片，而不是在动画途中的窗口高度上反复累加溢出量。
    static func translationTargetHeight(current: CGFloat, measured: CGFloat, manual: Bool) -> CGFloat {
        guard !manual, measured.isFinite, measured > 0 else { return current }
        return min(conversationHeight, max(readingMinimum, ceil(measured)))
    }

    private func scheduleTranslationHeight(id: UUID, measured: CGFloat) {
        guard viewModel.currentTransformCardId == id else { return }
        translationHeightTask?.cancel()
        translationHeightTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(55))
            guard !Task.isCancelled, let self, let panel, !panel.inLiveResize,
                  (panel as? FloatingPanel)?.isResizingFromEdge != true,
                  viewModel.currentTransformCardId == id, viewModel.activeAction == .translate,
                  !viewModel.isStreaming, !viewModel.isListening, !viewModel.isTranscribing,
                  !isPreparingTransform else { return }
            let height = Self.translationTargetHeight(current: panel.frame.height, measured: measured,
                                                      manual: manuallySizedTranslation)
            setPanelHeight(height, animated: panel.isVisible)
        }
    }
    
    private func resizeForVoice() {
        setPanelHeight(Self.voiceHeight, animated: panel?.isVisible == true)
    }
    
    private func resizeForConversation() {
        if let panel, panel.frame.width != conversationWidth {
            var frame = panel.frame
            frame.size.width = conversationWidth
            if let bounds = panel.screen?.visibleFrame {
                frame.origin.x = max(bounds.minX, min(frame.minX, bounds.maxX - frame.width))
            }
            panel.setFrame(frame, display: true)
        }
        let current = panel?.frame.height ?? Self.conversationHeight
        setPanelHeight(
            max(current, Self.conversationHeight, conversationHeightFloor),
            animated: panel?.isVisible == true
        )
    }
    
    // MARK: - 面板内快捷键
    
    /// ⌘↩ 替换 / ⌘C 复制 / ⌘R 重译。
    /// 输入框里已经选中文字时，⌘C 让给系统复制，不抢用户的操作。
    private func handlePanelShortcut(_ event: NSEvent) -> Bool {
        guard panel?.isKeyWindow == true else { return false }
        // 空选区下输入的是待翻译原文，不应触发首键追问或旧结果写回。
        if viewModel.activeAction == .translate, viewModel.captureHint != nil { return false }
        if viewModel.activeAction == .translate, !viewModel.isListening, !viewModel.isTranscribing,
           viewModel.previewImage == nil,
           Self.startsQuestion(keyCode: event.keyCode, modifiers: event.modifierFlags,
                               characters: event.charactersIgnoringModifiers) {
            // 不吞键、不手拼 characters，让原编辑器继续处理首键、中文组字、死键和粘贴。
            viewModel.beginTypedQuestion()
            return false
        }
        guard event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command
        else { return false }
        
        switch event.keyCode {
        case 9: // 明确按 ⌘V 允许重新带入已过期的图片，普通文字交给原生输入框。
            guard viewModel.activeAction == .chat, !viewModel.isListening, !viewModel.isTranscribing,
                  !viewModel.checkingSelection, viewModel.previewImage == nil else { return false }
            return viewModel.pasteQuestionImage()
        case 36, 76: // Return / Enter
            // ⌘↩ 永远是「把结果送回原处」，由 viewModel 决定送哪一条：
            // 翻译卡替换原文，可写回的回答插回光标，都不行就给一句提示。
            // 这个键必须吃掉——否则它会顺着输入框变成「发送」，把草稿发出去。
            viewModel.applyLatestResult()
            return true
        case 8: // C
            guard !hasTextSelection else { return false }
            guard viewModel.hasVisibleAssistant else { return false }
            viewModel.copyLastResult()
            return true
        case 15: // R
            guard viewModel.canRetranslate else { return false }
            viewModel.retranslate()
            return true
        default:
            return false
        }
    }
    
    static func startsQuestion(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String?) -> Bool {
        let keys = modifiers.intersection([.command, .option, .control, .shift, .function])
        if keys.contains(.command) { return keyCode == 9 && (keys == .command || keys == [.command, .shift, .option]) }
        guard keys.isDisjoint(with: [.function, .control]), let characters else { return false }
        return characters.unicodeScalars.contains {
            !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value)
        }
    }

    private var hasTextSelection: Bool {
        guard let textView = NSApp.keyWindow?.firstResponder as? NSTextView else { return false }
        return textView.selectedRange().length > 0
    }
    
    // MARK: - 入口一：⌘2（抓取 → 立即处理）
    
    /// 抓取选中内容并按当前动作处理。抓取期间不主动显示面板，
    /// 免得把面板自己截进选区，也免得抢走原 App 的焦点。
    func triggerTransform() {
        guard !ActionPanelController.shared.recordingSpeech,
              !VoiceTypingController.shared.isActive, !ScreenshotCapture.isActive,
              !LongScreenshotController.shared.isActive else { return }
        // 面板开着的时候按 ⌘2，先让位，否则模拟 ⌘C 会打在 KoK 自己身上
        if isVisible { hideWindow() }
        isPreparingTransform = true
        resizeForTranslation()
        viewModel.prepareForNewOpening()
        viewModel.activeAction = .translate
        viewModel.beginTransform()
    }
    
    // MARK: - 朗读选中文字（可选快捷键）

    /// 全局快捷键「朗读选中文字」。
    ///
    /// 选区仍然走和 ⌘2 同一套：模拟 ⌘C → 读剪贴板 → 恢复原剪贴板。
    /// 所以选中的是别的 App 里的单词，还是面板译文里刚用鼠标划的生词，都能读。
    /// - 同一段文字正在读：再按一次停止；
    /// - 换了一段文字：停掉旧的，读新的；
    /// - 没有选中文字：正在读就停止，否则给一句能解决问题的提示。
    func pronounceSelection() {
        guard !isCapturingPronunciation, !ActionPanelController.shared.recordingSpeech else { return }
        guard !VoiceTypingController.shared.isActive,
              !ScreenshotCapture.isActive,
              !LongScreenshotController.shared.isActive,
              !viewModel.isListening,
              !viewModel.isTranscribing else { return }

        isCapturingPronunciation = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isCapturingPronunciation = false }

            let capture = await SelectionProvider.capture()
            guard let text = capture.text,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                if self.viewModel.speakingPronunciation != nil {
                    self.viewModel.stopPronunciation()
                } else {
                    self.presentPronunciationCaptureEmpty()
                }
                return
            }

            switch self.viewModel.pronounceSelection(text) {
            case .started(let truncated):
                if truncated {
                    StatusToast.shared.show(
                        message: "内容较长，只朗读前 \(PronunciationText.maxCharacters) 字",
                        systemImage: "speaker.wave.2",
                        tint: KOKColor.inkSecondary
                    )
                }
            case .unavailable:
                StatusToast.shared.show(
                    message: "这台 Mac 没有可用的朗读声音",
                    systemImage: "speaker.slash",
                    tint: KOKColor.warning
                )
            case .empty, .stopped:
                break
            }
        }
    }

    private func presentPronunciationCaptureEmpty() {
        if Permissions.accessibilityTrusted {
            StatusToast.shared.show(
                message: "没有选中可朗读的文字，请先选中单词或文字",
                systemImage: "speaker.slash",
                tint: KOKColor.warning
            )
        } else {
            StatusToast.shared.show(
                message: "朗读选中文字需要「辅助功能」权限",
                systemImage: "speaker.slash",
                tint: KOKColor.warning,
                actions: [
                    StatusToast.Action(title: "去授权") { Permissions.grantAccessibility() }
                ]
            )
        }
    }

    /// 仅在用户点击「翻译示例」时调用。不抓取外部选区，也不走对话服务。
    func presentOnboardingSample() {
        guard viewModel.canStartGuideSample else { return }
        resizeForTranslation()
        viewModel.startGuideSample()
        viewModel.onNeedsForeground?()
    }

    // MARK: - 入口二：⌘3（点按打开 / 按住说话）
    
    /// 打开面板并聚焦输入框。已可见时只聚焦、不关闭——
    /// 否则「按住问完 → 点按追问」会变成把面板关了。
    func openChat() {
        guard !ActionPanelController.shared.recordingSpeech else { return }
        // 从菜单显式打开时不抓取，也不继承上轮写回权限。
        viewModel.noteRoundWithoutCapture()
        viewModel.activeAction = .chat
        resizeForConversation()
        if !isVisible {
            showWindow(activate: true)
        } else {
            panel?.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        viewModel.requestFocus()
    }

    /// 语音输入（说话落字）没有找到可插入的窗口时，把文字退回 KoK 面板。
    /// 这是失败兜底，不能静默把用户刚说的话弄丢。
    func presentDictationFallback(
        text: String,
        message: String,
        needsAccessibility: Bool
    ) {
        openChat()
        viewModel.input = Self.appendingDictation(text, to: viewModel.input)

        StatusToast.shared.show(
            message: message,
            systemImage: "text.cursor",
            tint: KOKColor.warning,
            actions: needsAccessibility
                ? [
                    StatusToast.Action(title: "去授权") {
                        Permissions.grantAccessibility()
                    }
                ]
                : []
        )
    }
    
    static func appendingDictation(_ text: String, to draft: String) -> String {
        guard !text.isEmpty else { return draft }
        return draft + (draft.isEmpty || draft.hasSuffix("\n") ? "" : "\n") + text
    }

    private var canStartQuestion: Bool {
        questionAreaTask == nil && !hasPendingChatPress && !ActionPanelController.shared.recordingSpeech &&
            !VoiceTypingController.shared.isActive && !LongScreenshotController.shared.isActive &&
            !viewModel.isListening && !viewModel.isTranscribing
    }

    /// 在激活浮窗之前锁定来源。⌘3 与 Fn 各走一次同样的取材，不嵌套长按计时。
    private func prepareQuestion(at pointer: CGPoint? = nil) -> Bool {
        if ScreenshotCapture.isActive {
            guard let image = ScreenshotCapture.takeQuestionImage() else { return false }
            viewModel.startShortcutSelection { image }
        } else if let (context, draft) = ActionPanelController.shared.questionDraft {
            var prepared = context
            if context.isEmpty, let image = selections?.takePreparedImage() { prepared = image }
            viewModel.startShortcutSelection { prepared }
            if !draft.isEmpty { viewModel.input = Self.appendingDictation(draft, to: viewModel.input) }
        } else if ActionPanelController.shared.isVisible {
            return false
        } else if let selections {
            if panel?.isKeyWindow == true || panel == nil {
                // 在已打开的提问框内，明确附加的材料优先于新的指向。
                if pointer != nil, !viewModel.canRetargetQuestion { return true }
                if let image = selections.takePreparedImage() {
                    viewModel.attachPreparedImage(image)
                } else if panel != nil, let source = NSWorkspace.shared.frontmostApplication,
                          viewModel.canRetargetQuestion {
                    // 浮窗还在时，指向另一张图片可直接按原键重取，保留问题草稿。
                    let request = selections.request(for: source, at: pointer)
                    if request.pointer != nil {
                        viewModel.startShortcutSelection(keepingDraft: true) {
                            await selections.capture(from: source, forAction: false, request: request, imageOnly: true)
                        }
                    }
                }
            } else if let source = NSWorkspace.shared.frontmostApplication {
                let request = selections.request(for: source, at: pointer)
                viewModel.startShortcutSelection {
                    await selections.capture(from: source, forAction: false, request: request)
                }
            }
        }
        return true
    }

    @discardableResult
    func beginFnCommand(at pointer: CGPoint) -> Bool {
        let followUp = panel?.isKeyWindow == true && viewModel.activeAction == .chat
        guard canStartQuestion, prepareQuestion(at: pointer) else { return false }
        holdingFn = true
        viewModel.activeAction = .chat
        viewModel.beginVoice(captureSelection: false, command: followUp ? .followUp : .newTask)
        resizeForVoice()
        showWindow(activate: false, makeKey: false)
        return true
    }

    func endFnCommand(cancelled: Bool) {
        guard holdingFn else { return }
        holdingFn = false
        if cancelled {
            hideWindow()
        } else if viewModel.isListening {
            // transcript 在下一轮识别启动前可能仍是上轮的最终文本。
            guard viewModel.voice.isRecording else {
                // 还在等授权或连接识别服务。松手必须停止，不能在下一句话开始时才开录。
                viewModel.cancelVoice()
                viewModel.voiceError = "录音还没开始。按住 Fn，看到「正在听指令」再说话。"
                focusAfterSelection()
                return
            }
            viewModel.endVoiceAndSend()
        }
    }

    func chatKeyDown() {
        guard !FunctionKeyMonitor.shared.physicalFnDown, canStartQuestion, prepareQuestion() else { return }
        resizeForConversation()
        showWindow(activate: false, makeKey: false)

        holdTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.holdThreshold * 1_000_000_000))
            guard !Task.isCancelled, self?.isVisible == true else { return }
            self?.isHolding = true
            self?.viewModel.activeAction = .chat
            self?.resizeForVoice()
            self?.viewModel.beginVoice(captureSelection: false)
        }
    }

    func chatKeyUp() {
        guard let press = holdTask else { return }
        holdTask = nil
        press.cancel()
        if isHolding {
            isHolding = false
            if viewModel.isTranscribing { return }
            if viewModel.voice.transcript.isEmpty
                && (!viewModel.voice.isRecording || viewModel.voice.recordingDuration < Self.slowTapGrace) {
                viewModel.cancelVoice()
            } else {
                viewModel.endVoiceAndSend()
                return
            }
        }
        focusAfterSelection()
    }

    private func focusAfterSelection() {
        // 模拟复制期间不能抢焦点。读取完成后再让输入框接收键盘事件。
        tapTask = Task { [weak self] in
            guard let self else { return }
            await viewModel.finishShortcutTap()
            guard !Task.isCancelled else { return }
            tapTask = nil
            focusPanel()
        }
    }

    private func cancelChatPress() {
        holdingFn = false
        holdTask?.cancel()
        holdTask = nil
        tapTask?.cancel()
        tapTask = nil
        isHolding = false
    }

    private func focusPanel() {
        viewModel.noteRoundWithoutCapture()
        viewModel.activeAction = .chat
        resizeForConversation()
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        viewModel.requestFocus()
    }

    /// 面板临时让位，拖完直接回到原来的位置。不会执行 hideWindow 里的草稿清理。
    private func addSelectedArea() {
        guard questionAreaTask == nil, viewModel.canChooseQuestionArea, !hasPendingChatPress,
              !ScreenshotCapture.isActive, !LongScreenshotController.shared.isActive,
              !ActionPanelController.shared.recordingSpeech, !VoiceTypingController.shared.isActive,
              let panel, isVisible else { return }
        guard ScreenshotCapture.hasPermission else {
            ScreenshotCapture.requestPermission()
            showScreenshotPermissionHint()
            viewModel.showNotice("请在系统设置中允许 KoK 录制屏幕，授权后重新打开应用。", seconds: 5)
            return
        }

        selectionOutline.hide()
        stopMonitors()
        panel.orderOut(nil)
        questionAreaTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                questionAreaTask = nil
                if !Task.isCancelled, self.panel === panel {
                    panel.makeKeyAndOrderFront(nil)
                    NSApp.activate()
                    startMonitors()
                    viewModel.requestFocus()
                }
            }
            do {
                try Task.checkCancellation()
                try await viewModel.chooseQuestionArea { try await ScreenshotCapture.captureQuestionArea() }
            } catch ScreenshotCapture.CaptureError.cancelled, is CancellationError {
                // Esc 只退出这一层，旧图片及问题原样保留。
            } catch {
                if !Task.isCancelled { viewModel.showNotice(error.localizedDescription, seconds: 4) }
            }
        }
    }

    // MARK: - 截图
    
    /// 独立截图：框选后进入 KoK 自己的标注浮层，确认复制或保存。
    func captureScreenshot() {
        guard !hasPendingChatPress, !ActionPanelController.shared.recordingSpeech, !ScreenshotCapture.isActive,
              !LongScreenshotController.shared.isActive,
              !VoiceTypingController.shared.isActive,
              !viewModel.isListening,
              !viewModel.isTranscribing else {
            return
        }
        selectionOutline.hide()
        Task { @MainActor in
            do {
                let outcome = try await ScreenshotCapture.captureWithEditor()
                UsageMetricsStore.shared.record(.screenshotCaptured)
                switch outcome {
                case .questionTaken, .questionArea: break
                case .copied(let result):
                    handleScreenshotCopied(result)
                case .saved(let url):
                    showScreenshotSaved(url)
                case .reference(let output):
                    ActionPanelController.shared.offerScreenshot(output)
                case .context(let output):
                    attachScreenshotContext(output)
                case .translate(let output):
                    UsageMetricsStore.shared.record(.ocrTranslated)
                    ScreenshotPageTranslationWindowController.shared.show(output)
                case .longScreenshot(let selection):
                    LongScreenshotController.shared.start(selection: selection)
                }
            } catch ScreenshotCapture.CaptureError.cancelled {
                // 用户按 Esc / 取消，不打扰
            } catch ScreenshotCapture.CaptureError.busy {
                // 已经有截图会话在跑，忽略重复触发
            } catch ScreenshotCapture.CaptureError.permissionDenied {
                showScreenshotPermissionHint()
            } catch {
                NSSound.beep()
                Diagnostics.log("screenshot: 失败 \(error.localizedDescription)")
                StatusToast.shared.show(
                    message: "截图没有成功：\(error.localizedDescription)",
                    systemImage: "exclamationmark.triangle.fill",
                    tint: KOKColor.warning
                )
            }
        }
    }

    /// 截图工具栏的「作为上下文」：直接把截图带到提问面板，不经过剪贴板。
    private func attachScreenshotContext(_ output: ScreenshotRenderedImage) {
        guard let image = ImageEncoder.encode(data: output.pngData) else {
            StatusToast.shared.show(
                message: "截图无法作为上下文：编码图片失败",
                systemImage: "exclamationmark.triangle.fill",
                tint: KOKColor.warning
            )
            return
        }
        viewModel.attachScreenshot(image)
        openChat()
    }

    /// 截图复制成功：只闪一下状态栏图标，不弹提示；恢复原剪贴板的出口临时留在状态栏菜单。
    private func handleScreenshotCopied(_ result: ScreenshotCapture.CopyResult) {
        StatusToast.shared.flashStatusIcon()
        guard NSPasteboard.general.changeCount == result.changeCount,
              let ticket = ClipboardImageProvenance.ticket(on: .general) else { return }
        PointedSelection.shared.recordScreenshot(ticket: ticket)
        pendingScreenshotClipboardRestore = PendingScreenshotClipboardRestore(
            snapshot: result.snapshot,
            ticket: ticket,
            expiresAt: Date().addingTimeInterval(Self.screenshotClipboardRestoreLifetime)
        )

        screenshotClipboardRestoreCleanupTask?.cancel()
        screenshotClipboardRestoreCleanupTask = Task { [weak self] in
            let nanoseconds = UInt64(Self.screenshotClipboardRestoreLifetime * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.clearScreenshotClipboardRestore()
        }
    }

    /// 长截图等其它截图结果复制成功后，复用同一套状态栏恢复/闪烁反馈。
    func recordScreenshotCopy(_ result: ScreenshotCapture.CopyResult) {
        handleScreenshotCopied(result)
    }

    /// 状态栏右键菜单据此决定要不要显示「恢复原剪贴板」。
    var hasScreenshotClipboardRestore: Bool {
        guard let pending = pendingScreenshotClipboardRestore,
              Date() < pending.expiresAt else {
            return false
        }
        return ClipboardImageProvenance.ticket(on: .general) == pending.ticket
    }

    /// 从状态栏菜单恢复截图复制前的剪贴板内容。
    func restoreScreenshotClipboard() {
        guard let pending = pendingScreenshotClipboardRestore else { return }
        let current = NSPasteboard.general.changeCount
        let restored = hasScreenshotClipboardRestore && pending.snapshot.restoreIfUnchanged(expected: current)
        clearScreenshotClipboardRestore()

        if restored {
            StatusToast.shared.show(
                message: "已恢复原来的剪贴板内容",
                systemImage: "arrow.uturn.backward.circle.fill"
            )
        } else {
            StatusToast.shared.show(
                message: "剪贴板之后被改过，没有恢复",
                systemImage: "exclamationmark.triangle.fill",
                tint: KOKColor.warning
            )
        }
    }

    private func clearScreenshotClipboardRestore() {
        screenshotClipboardRestoreCleanupTask?.cancel()
        screenshotClipboardRestoreCleanupTask = nil
        pendingScreenshotClipboardRestore = nil
    }

    private func showScreenshotSaved(_ url: URL) {
        let savedPath = (url.path as NSString).abbreviatingWithTildeInPath
        StatusToast.shared.flashStatusIcon()
        StatusToast.shared.show(
            message: "已保存截图：\(savedPath)",
            actions: [
                StatusToast.Action(title: "在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            ],
            duration: 10
        )
    }

    /// 缺屏幕录制权限：每次启动只提示一次，带「去授权」。
    /// （系统弹窗被拒之后不会再弹，所以直接给一个跳系统设置的按钮。）
    private static var didShowScreenshotPermissionHint = false

    private func showScreenshotPermissionHint() {
        guard !Self.didShowScreenshotPermissionHint else { return }
        Self.didShowScreenshotPermissionHint = true

        StatusToast.shared.show(
            message: "截图需要「屏幕录制」权限。授权之后要退出 KoK 再打开才生效。",
            systemImage: "exclamationmark.triangle.fill",
            tint: KOKColor.warning,
            actions: [
                StatusToast.Action(title: "去授权") {
                    guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
                    NSWorkspace.shared.open(url)
                }
            ]
        )
    }
    
    #if DEBUG
    /// 调试用：离屏渲染三种面板状态，方便在没有录屏权限时检查布局。
    func debugRenderPreview() {
        let sampleSource = "Hello world. This is a sample translation."
        let sampleResult = "你好，世界。这是一段示例译文。"
        
        let translateVM = ChatViewModel()
        translateVM.prepareForNewOpening()
        translateVM.activeAction = .translate
        translateVM.messages = [
            ChatMessage(role: .user, parts: [.text(sampleSource)], hidden: true),
            ChatMessage(
                role: .assistant,
                parts: [.text(sampleResult)],
                transformSource: sampleSource,
                transformActionId: ChatAction.translate.rawValue
            ),
        ]
        translateVM.adoptLatestTransformCardAsCurrent()
        renderPreview(
            ChatView(viewModel: translateVM),
            height: Self.compactHeight,
            to: "/tmp/kok-preview-translate.png"
        )

        let longSource = "This is a long selected passage used to check how the compact translation panel behaves when the result needs more room."
        let longResult = String(
            repeating: "这是一段较长的示例译文，用来检查翻译结果超过紧凑高度时，面板能否按内容长到合适的阅读高度，超过上限后再转为可滚动查看。",
            count: 8
        )
        let longTranslateVM = ChatViewModel()
        longTranslateVM.prepareForNewOpening()
        longTranslateVM.activeAction = .translate
        longTranslateVM.messages = [
            ChatMessage(role: .user, parts: [.text(longSource)], hidden: true),
            ChatMessage(
                role: .assistant,
                parts: [.text(longResult)],
                transformSource: longSource,
                transformActionId: ChatAction.translate.rawValue
            ),
        ]
        longTranslateVM.adoptLatestTransformCardAsCurrent()
        renderPreview(
            ChatView(viewModel: longTranslateVM),
            height: Self.conversationHeight,
            to: "/tmp/kok-preview-translate-long.png"
        )
        
        let emptyVM = ChatViewModel()
        emptyVM.prepareForNewOpening()
        emptyVM.activeAction = .translate
        renderPreview(
            ChatView(viewModel: emptyVM),
            height: Self.compactHeight,
            to: "/tmp/kok-preview-empty.png"
        )
        
        let chatEmptyVM = ChatViewModel()
        chatEmptyVM.prepareForNewOpening()
        chatEmptyVM.activeAction = .chat
        renderPreview(
            ChatView(viewModel: chatEmptyVM),
            height: Self.conversationHeight,
            to: "/tmp/kok-preview-chat-empty.png"
        )

        let chatVM = ChatViewModel()
        chatVM.prepareForNewOpening()
        chatVM.activeAction = .chat
        chatVM.messages = [
            ChatMessage(role: .user, parts: [.text("这个 API 的 error 怎么解？")]),
            ChatMessage(
                role: .assistant,
                parts: [.text("先看返回的 `error.code`：`401` 通常是 API Key 无效，`429` 则是限流。把完整报错贴上来，我可以继续帮你定位。")]
            ),
            ChatMessage(role: .user, parts: [.text("那 429 呢？")]),
            ChatMessage(
                role: .assistant,
                parts: [.text("`429` 表示触发了限流。先读取响应头里的 `Retry-After`，做指数退避后再重试，不要立刻重发。")]
            ),
        ]
        renderPreview(
            ChatView(viewModel: chatVM),
            height: Self.conversationHeight,
            to: "/tmp/kok-preview-chat.png"
        )

        // 真机上面板会叠在桌面上：浅色壁纸最容易把玻璃洗成中灰。
        // 离屏多渲染一张浅底合成图，避免只检查“透明底”而漏掉对比度。
        let lightBackdrop = ZStack {
            LinearGradient(
                colors: [Color(red: 0.98, green: 0.97, blue: 0.94), Color(red: 0.84, green: 0.89, blue: 0.93)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            ChatView(viewModel: chatVM)
                .frame(width: preferredWidth - 32, height: Self.conversationHeight - 32)
        }
        .frame(width: preferredWidth, height: Self.conversationHeight)
        renderPreview(
            lightBackdrop,
            height: Self.conversationHeight,
            to: "/tmp/kok-preview-chat-light-backdrop.png"
        )
        
        let voiceVM = ChatViewModel()
        voiceVM.prepareForNewOpening()
        voiceVM.activeAction = .chat
        voiceVM.isListening = true
        (voiceVM.voice as? VoiceInputService)?.debugConfigure(transcript: "这个 API 的 error 怎么解？", level: 0.62)
        renderPreview(
            ChatView(viewModel: voiceVM),
            height: Self.voiceHeight,
            to: "/tmp/kok-preview-voice.png"
        )
        
        Diagnostics.log("debug: panel previews rendered")
    }
    
    private func renderPreview<V: View>(_ view: V, height: CGFloat, to path: String) {
        let size = NSSize(width: preferredWidth, height: height)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        Diagnostics.log("debug: rendered \(path)")
    }
    #endif
}
