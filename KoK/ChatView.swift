//
//  ChatView.swift
//  KoK
//
//  快速问答面板界面：工具栏 + 消息区 + 自适应输入框。
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ChatView: View {
    @ObservedObject var viewModel: ChatViewModel
    var onDismiss: (() -> Void)?
    var onTranslationHeightChange: ((UUID, CGFloat) -> Void)?
    private static let toolbarHeight: CGFloat = 44
    private static let restingEditorHeight: CGFloat = 1

    /// 空状态里显示真实快捷键（用户可能在设置里改过）
    @ObservedObject private var hotKeys = HotKeyManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @FocusState private var inputFocused: Bool
    @State private var dragOffset: CGPoint?
    @State private var showingHistory = false
    /// 只在越过底部阈值时翻转；不保存连续滚动位置，避免整棵消息列表随滚动重算。
    @State private var showsBottomFade = false

    /// 滚动判定状态。
    ///
    /// 这些值**只被滚动回调读取、不参与渲染**，所以刻意不放进 `@State`：
    /// 之前用 @State 时，每一次滚动几何变化都会让整棵视图（含消息列表的
    /// LazyVStack）重算，懒加载布局又反过来改变几何 —— 两者互相喂饭，
    /// 主线程 100% 空转、界面彻底卡死（实测 3 小时 45 分 100% CPU）。
    /// 放进普通类实例后，改字段不会触发视图刷新，这条回路就断了。
    @State private var scrollState = ScrollState()

    final class ScrollState {
        var isAtBottom = true
        var followTail = true
        var userScrolling = false
        var lastMessageCount = 0
        var lastScrollAt = Date.distantPast
    }

    private nonisolated struct ResultMeasurement: Equatable, Sendable {
        let id: UUID
        let height: CGFloat
    }

    private let bottomAnchor = "chat-bottom"
    private var isVoiceSurfaceActive: Bool { viewModel.isListening || viewModel.isTranscribing }
    private var toastTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(insertion: .opacity.combined(with: .move(edge: .top)), removal: .opacity)
    }
    private var bannerTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .opacity.combined(with: .move(edge: .bottom))
    }
    private var messageTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .move(edge: .bottom)),
                removal: .opacity
            )
    }

    private var isReading: Bool { viewModel.activeAction == .translate }

    private var standalone: Bool {
        isReading && !isVoiceSurfaceActive && viewModel.currentTransformCardId != nil
    }

    /// 对话与翻译共用同一张动态纸面，工具栏只用一个随系统外观解析的文字色，切换动作不跳色。
    private var toolbarInk: Color { KOKColor.inkSecondary }

    private func inlineFailure(for message: ChatMessage) -> TranslationCard.Failure? {
        guard isReading, message.id == viewModel.currentTransformCardId,
              message.transformState == .failed || message.transformState == .truncated,
              let detail = viewModel.errorMessage else { return nil }
        return TranslationCard.Failure(detail: detail, actionTitle: viewModel.errorAction?.title) {
            viewModel.performErrorAction()
        }
    }

    var body: some View {
        Group {
            if isVoiceSurfaceActive {
                listeningView
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
            } else {
                VStack(spacing: 0) {
                    toolbar
                    if let context = expandedContext {
                        QuestionContextView(
                            context: context,
                            preview: { viewModel.preview($0) },
                            removeImage: { viewModel.removeContextImage() },
                            removeText: { viewModel.removeContextText() },
                            removeAll: { viewModel.removeContext() }
                        )
                        .transition(.opacity)
                    } else if visibleMessages.isEmpty {
                        emptyState
                            .id(viewModel.activeAction)
                            .transition(.opacity)
                    } else {
                        transcript
                            .transition(.opacity)
                    }
                    if let error = viewModel.errorMessage,
                       visibleMessages.last.flatMap({ inlineFailure(for: $0) }) == nil {
                        errorBanner(error)
                            .transition(bannerTransition)
                    }
                    if let voiceError = viewModel.voiceError {
                        voiceErrorBanner(voiceError)
                            .transition(bannerTransition)
                    }
                    if !isReading {
                        if viewModel.checkingSelection || viewModel.selectionHint != nil {
                            selectionStatus
                        }
                        if viewModel.context != nil && expandedContext == nil { contextBar.transition(bannerTransition) }
                    }
                    // 使用同一个原生编辑器接收首键与输入法组字，切换时不重建或重放按键。
                    inputBar
                        .frame(height: isReading ? Self.restingEditorHeight : nil)
                        .opacity(isReading ? 0 : 1)
                        .allowsHitTesting(!isReading)
                        .accessibilityHidden(isReading)
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // 对话、翻译、空态 / 错误态共用同一张动态纸面，切换动作时背景不跳色。
            KOKChatPanelBackground(cornerRadius: KOKRadius.window)
        }
        .clipShape(RoundedRectangle(cornerRadius: KOKRadius.window, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: KOKRadius.window, style: .continuous)
                .stroke(KOKColor.hairline, lineWidth: 1)
        )
        .tint(KOKAccent.base)
        .onAppear { focusInput() }
        .onChange(of: viewModel.focusRequest) { _, _ in focusInput() }
        .onChange(of: viewModel.captureHint != nil) { _, showingManualInput in
            if showingManualInput { inputFocused = false }
            else if isReading { focusInput() }
        }
        .onChange(of: viewModel.input) { _, newValue in
            // 开始打字 = 从「翻译」切到「提问」。翻译是主入口，
            // 但只要用户开始打字，就是在追问，不需要再点别的东西。
            if !newValue.isEmpty, isReading {
                viewModel.beginTypedQuestion()
            }
        }
        .overlay {
            if let image = viewModel.previewImage {
                ImagePreviewOverlay(image: image) { viewModel.closePreview() }
            }
        }
        .overlay(alignment: .top) {
            Group {
                if viewModel.canUndoConversationClear, visibleMessages.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10, weight: .semibold))
                        Text("已开始新对话")
                            .font(KOKType.label)
                        Button("撤销") { viewModel.undoConversationClear() }
                            .buttonStyle(KOKLinkButtonStyle())
                            .help("恢复刚才的对话和草稿")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(KOKColor.surface, in: Capsule())
                    .overlay(Capsule().stroke(KOKColor.hairline, lineWidth: 1))
                    .padding(.top, 52)
                    .transition(toastTransition)
                } else if let notice = viewModel.notice {
                    toastPill(notice)
                } else if viewModel.copyFeedback {
                    toastPill("已复制")
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: KOKRadius.window, style: .continuous))
        .kokAnimation(KOKMotion.layout, value: isVoiceSurfaceActive)
        .kokAnimation(KOKMotion.state, value: viewModel.messages.count)
        .kokAnimation(KOKMotion.state, value: visibleMessages.isEmpty)
        .kokAnimation(KOKMotion.state, value: viewModel.activeAction)
        .kokAnimation(KOKMotion.state, value: viewModel.errorMessage)
        .kokAnimation(KOKMotion.state, value: viewModel.voiceError)
        .kokAnimation(KOKMotion.state, value: viewModel.context != nil)
        .kokAnimation(KOKMotion.feedback, value: viewModel.copyFeedback)
        .kokAnimation(KOKMotion.state, value: viewModel.notice)
        .kokAnimation(KOKMotion.state, value: viewModel.captureHint)
        .kokAnimation(KOKMotion.state, value: viewModel.canUndoConversationClear)
        .kokAnimation(KOKMotion.state, value: viewModel.selectedEngineName)
        .kokAnimation(KOKMotion.state, value: viewModel.direction)
    }

    private func toastPill(_ text: String) -> some View {
        Text(text)
            .font(KOKType.label)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(KOKColor.surface, in: Capsule())
            .overlay(Capsule().stroke(KOKColor.hairline, lineWidth: 1))
            .padding(.top, 52)
            .transition(toastTransition)
            .allowsHitTesting(false)
    }

    private var listeningView: some View {
        VoiceQuestionView(viewModel: viewModel, onDismiss: onDismiss)
    }

    // MARK: - 工具栏

    private var toolbar: some View {
        HStack(spacing: 8) {
            if viewModel.activeAction.supportsDirection {
                directionMenu
                    .transition(.opacity)
            }

            engineMenu
            Spacer(minLength: 4)

            if standalone, !viewModel.isStreaming, let card = viewModel.displayedMessages.last,
               card.transformState == nil, card.canCopyContent {
                Button {
                    ActionPanelController.shared.offer(card.content, source: "译文")
                } label: {
                    Image(systemName: "bolt.horizontal.circle").font(.system(size: 13)).frame(width: 28, height: 28)
                }
                .buttonStyle(IconButtonStyle()).foregroundStyle(toolbarInk)
                .help("用动作处理译文").accessibilityLabel("用动作处理译文")
            }

            // 此刻没有结果就不摆一个灰着的按钮；第一份结果出现时再淡入。
            if canOpenHistory {
                Button { showingHistory.toggle() } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(IconButtonStyle())
                .foregroundStyle(toolbarInk)
                .help("结果历史")
                .accessibilityLabel("结果历史")
                .popover(isPresented: $showingHistory) {
                    HistoryPopover(viewModel: viewModel, isPresented: $showingHistory)
                }
                .transition(.opacity)
            }

            // 只在提问形态且确实已有内容时出现；空对话不需要一个灰着的新建按钮。
            if viewModel.activeAction == .chat, !viewModel.messages.isEmpty {
                Button { viewModel.clear() } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(IconButtonStyle())
                .foregroundStyle(toolbarInk)
                .help("新对话（可撤销）")
                .accessibilityLabel("新对话")
                .transition(.opacity)
            }

            Button { onDismiss?() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(IconButtonStyle())
            .foregroundStyle(toolbarInk)
            .help("关闭 (Esc)")
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 12)
        .frame(height: Self.toolbarHeight)
        .kokAnimation(KOKMotion.state, value: canOpenHistory)
        .kokAnimation(KOKMotion.state, value: viewModel.activeAction)
        .kokAnimation(KOKMotion.state, value: viewModel.messages.isEmpty)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { _ in
                    guard let window = NSApp.keyWindow else { return }
                    let currentLocation = NSEvent.mouseLocation
                    if dragOffset == nil {
                        dragOffset = CGPoint(
                            x: currentLocation.x - window.frame.origin.x,
                            y: currentLocation.y - window.frame.origin.y
                        )
                    }
                    if let offset = dragOffset {
                        window.setFrameOrigin(CGPoint(
                            x: currentLocation.x - offset.x,
                            y: currentLocation.y - offset.y
                        ))
                    }
                }
                .onEnded { _ in dragOffset = nil }
        )
    }

    // MARK: - 工具栏菜单

    /// 引擎菜单：只管引擎。
    private var engineMenu: some View {
        Menu {
            Section("服务") {
                EngineMenuContent(
                    groups: viewModel.engineManager.engineGroups(chatOnly: !viewModel.activeAction.usesTranslationPath),
                    selectedId: viewModel.activeAction.usesTranslationPath
                        ? viewModel.engineManager.selectedEngineId
                        : viewModel.engineManager.selectedChatEngine?.id
                ) { id in
                    viewModel.selectEngine(id: id)
                }
            }
        } label: {
            Text(viewModel.selectedEngineName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(toolbarInk)
                .lineLimit(1)
                .truncationMode(.tail)
                .contentTransition(.opacity)
                .padding(.vertical, 5)
                .frame(maxWidth: isReading ? 122 : 168, alignment: .leading)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        // 菜单按钮会吃掉 HStack 剩下的全部宽度，导致标题栏几乎无处可拖；
        // 让它只占当前引擎名需要的宽度，其余区域交还给 HStack 的拖动手势。
        .fixedSize(horizontal: true, vertical: false)
        .tint(toolbarInk)
        .help("切换服务 · \(viewModel.selectedEngineName)")
        .accessibilityLabel("切换服务，当前 \(viewModel.selectedEngineName)")
    }

    /// 翻译方向单独一个菜单：当前方向一眼看得见，不用点开引擎菜单去找。
    private var directionMenu: some View {
        Menu {
            ForEach(TranslateDirection.allCases) { dir in
                Button {
                    viewModel.selectDirection(dir)
                } label: {
                    HStack {
                        Text(dir.title)
                        if dir == viewModel.direction {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(toolbarInk.opacity(0.85))
                Text(viewModel.direction.title)
                    .font(KOKType.label)
                    .foregroundStyle(toolbarInk)
                    .contentTransition(.opacity)
            }
        }
        .menuStyle(.borderlessButton)
        .tint(toolbarInk)
        .padding(.vertical, 5)
        .fixedSize()
        .help("翻译方向：\(viewModel.direction.title)")
        .accessibilityLabel("翻译方向，当前 \(viewModel.direction.title)")
    }

    // MARK: - 消息区
    
    private func transcriptRow(_ message: ChatMessage, isLast: Bool) -> some View {
        MessageRow(
            message: message, standalone: standalone,
            // 只有「正在流式的那一条」才算流式：否则一有请求在跑，
            // 历史消息上的复制 / 替换按钮会全部消失
            isStreaming: viewModel.isStreaming && isLast,
            failure: inlineFailure(for: message),
            isCurrentTransform: isReading && message.id == viewModel.currentTransformCardId,
            isSpeakingSource: viewModel.speakingPronunciation == .source(message.id),
            isSpeakingResult: viewModel.speakingPronunciation == .result(message.id),
            onCopy: { viewModel.copyToPasteboard($0) },
            onPreview: { viewModel.preview($0) },
            onReplace: { viewModel.replaceSelection(cardId: message.id) },
            onApply: { viewModel.applyAnswer(messageId: message.id) },
            onAskFollowUp: { viewModel.askAboutCurrentCard() },
            onRetranslate: { viewModel.retranslate(cardId: message.id) },
            onSpeakSource: {
                viewModel.presentPronunciationOutcome(viewModel.pronounceSource(of: message))
            },
            onSpeakResult: {
                viewModel.presentPronunciationOutcome(viewModel.pronounceResult(of: message))
            }
        )
    }

    private var transcript: some View {
        // 一次求值后复用：以前 ForEach 的每一行都重新读取 visibleMessages，长对话是 O(n²)。
        let messages = viewModel.displayedMessages
        let resultID = standalone && !viewModel.isStreaming && viewModel.voiceError == nil
            && (viewModel.errorMessage == nil || messages.last.flatMap(inlineFailure(for:)) != nil)
            ? viewModel.currentTransformCardId : nil
        return ScrollViewReader { proxy in
            ScrollView {
                Group {
                    if standalone, let message = messages.last {
                        // 单张翻译必须按完整内容测量；懒加载会沿用旧卡片的估算高度。
                        transcriptRow(message, isLast: true)
                            .id(message.id)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                                transcriptRow(message, isLast: index == messages.count - 1)
                                    .transition(messageTransition)
                            }
                            Color.clear.frame(height: 1).id(bottomAnchor)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, standalone ? 8 : 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: ResultMeasurement?.self) { geometry in
                    resultID.map { ResultMeasurement(id: $0, height: geometry.size.height) }
                } action: { measurement in
                    guard let measurement else { return }
                    onTranslationHeightChange?(measurement.id, measurement.height + Self.toolbarHeight + Self.restingEditorHeight)
                }
            }
            // 不再强制浅色 knob 或常显轨道：滚动指示器交给系统按实际外观决定。
            .scrollContentBackground(.hidden)
            .scrollIndicators(.automatic, axes: .vertical)
            .onChange(of: viewModel.currentTransformCardId) { _, card in
                if isReading, let card { proxy.scrollTo(card, anchor: .top) }
            }
            .onChange(of: isReading) { _, reading in
                guard !reading else { return }
                scrollState.followTail = true
                proxy.scrollTo(bottomAnchor, anchor: .bottom)
            }
            .onScrollPhaseChange { _, phase in
                // 只有「用户自己在滑」时才重新判定要不要跟随，
                // 程序滚动 / 内容增长引起的几何变化不算（否则流式输出会把跟随关掉）
                switch phase {
                case .tracking, .interacting, .decelerating:
                    scrollState.userScrolling = true
                default:
                    scrollState.userScrolling = false
                }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                // 距底部 40pt 以内算「贴着底」
                geometry.contentSize.height - geometry.contentOffset.y - geometry.containerSize.height < 40
            } action: { _, atBottom in
                scrollState.isAtBottom = atBottom
                if scrollState.userScrolling { scrollState.followTail = atBottom }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.contentOffset.y - geometry.containerSize.height > 8
            } action: { _, shows in
                guard showsBottomFade != shows else { return }
                showsBottomFade = shows
            }
            .overlay(alignment: .bottom) {
                if showsBottomFade {
                    LinearGradient(
                        colors: [.clear, KOKColor.panelBottom],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 26)
                    .frame(maxWidth: .infinity)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .kokAnimation(KOKMotion.state, value: showsBottomFade)
            .onChange(of: viewModel.messages) { _, newValue in
                // 阅读长文从顶端开始，不跟随 token 将用户拉到末尾。
                guard !isReading else { return }
                let isNewMessage = newValue.count != scrollState.lastMessageCount
                scrollState.lastMessageCount = newValue.count
                // 用户自己发了新消息：无论之前在哪，都跟到底
                if isNewMessage, newValue.last?.role == .user { scrollState.followTail = true }
                guard scrollState.followTail else { return }

                // 流式输出时每个 token 都会改 messages，如果每次都带动画滚到底，
                // 就会变成「动画永远播不完」的持续布局 —— 大幅限流，并且流式期间不用动画。
                let now = Date()
                guard isNewMessage || now.timeIntervalSince(scrollState.lastScrollAt) >= 0.12 else { return }
                scrollState.lastScrollAt = now

                if isNewMessage && !viewModel.isStreaming && !reduceMotion {
                    withAnimation(KOKMotion.layout) {
                        proxy.scrollTo(bottomAnchor, anchor: .bottom)
                    }
                } else {
                    proxy.scrollTo(bottomAnchor, anchor: .bottom)
                }
            }
        }
    }

    /// 「变换卡片」的原文是一条隐藏消息（内容已经显示在卡片里了），不渲染
    private var visibleMessages: [ChatMessage] {
        viewModel.displayedMessages
    }

    private var expandedContext: SelectionProvider.Capture? {
        guard !isReading, let capture = viewModel.context, !capture.isEmpty,
              visibleMessages.isEmpty, !viewModel.needsEngineSetup else { return nil }
        return capture
    }

    private var emptyState: some View {
        // captureHint 只在翻译模式代表「这次没读到选区」；它替换空态里的通用说明，
        // 避免与操作说明重复。未授权时 VM 仍给 errorBanner 的「去授权」，这里不隐藏。
        let hint = isReading ? viewModel.captureHint : nil
        return PanelStartView(
            needsService: viewModel.needsEngineSetup,
            asking: viewModel.activeAction == .chat,
            shortcut: viewModel.activeAction == .chat ? chatShortcutText : translateShortcutText,
            openSettings: { viewModel.requestOpenEngineSettings() },
            hint: hint,
            onPaste: { viewModel.pasteForTranslation() },
            onTranslate: { viewModel.translateManualText($0) },
            focusRequest: viewModel.focusRequest
        )
    }

    /// 历史按钮在撤销窗口期间也要保持可用：清空之后历史是空的，
    /// 锚点一旦被禁用，弹窗可能被收掉，3 秒内的「撤销」就点不到了。
    private var canOpenHistory: Bool {
        !viewModel.history.isEmpty || viewModel.resultStore.canUndoClear
    }

    private var translateShortcutText: String {
        guard !hotKeys.conflictedActions.contains(.translate), !hotKeys.disabledActions.contains(.translate) else { return "" }
        return hotKeys.shortcut(for: .translate)?.displayString ?? ""
    }

    private var chatShortcutText: String {
        hotKeys.questionKeyLabel ?? ""
    }

    // MARK: - 错误条

    private func noticeBar(
        icon: String,
        text: String,
        tint: Color,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)

            Text(text)
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(KOKType.caption.weight(.semibold))
                        .foregroundStyle(KOKAccent.strong)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                }
                .buttonStyle(IconButtonStyle())
                .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            tint.opacity(0.08),
            in: RoundedRectangle(cornerRadius: KOKRadius.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KOKRadius.control, style: .continuous)
                .stroke(tint.opacity(0.16), lineWidth: 1)
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func errorBanner(_ text: String) -> some View {
        let needsPermission = viewModel.errorAction == .grantAccessibility
        return noticeBar(
            icon: needsPermission ? "hand.raised" : "exclamationmark.triangle.fill",
            text: text,
            tint: needsPermission ? KOKColor.inkSecondary : KOKColor.danger,
            actionTitle: viewModel.errorAction?.title,
            action: viewModel.errorAction == nil ? nil : { viewModel.performErrorAction() }
        )
    }

    // MARK: - 输入区

    /// 流式期间发送键变成停止键
    private var isBusy: Bool {
        viewModel.isStreaming
    }

    private var inputPlaceholder: String {
        if let context = viewModel.context {
            if context.image != nil && context.text != nil { return "想怎么处理？" }
            if context.image != nil { return "想了解图里的什么？" }
            if context.text != nil { return "想怎么处理这段文字？" }
        }
        return viewModel.messages.isEmpty ? "输入问题…" : "继续提问…"
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 2) {
            Button {
                viewModel.onSelectArea?()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "viewfinder").font(.system(size: 13, weight: .medium))
                    Text(viewModel.questionAreaTitle).font(KOKType.label)
                }
                .foregroundStyle(KOKColor.inkSecondary)
                .padding(.horizontal, 6)
                .frame(height: 30)
            }
            .buttonStyle(IconButtonStyle())
            .fixedSize()
            .disabled(!viewModel.canChooseQuestionArea)
            .help("拖动框选，松开后带回当前提问。保留文字与草稿，不会自动发送。")
            .accessibilityLabel(viewModel.questionAreaTitle)
            Rectangle().fill(KOKColor.hairline).frame(width: 1, height: 18).padding(.bottom, 6)
            TextField(
                inputPlaceholder,
                text: $viewModel.input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(KOKType.body)
                .lineLimit(1...6)
                .focused($inputFocused)
                .padding(.leading, 8)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onKeyPress(.return, phases: .down) { press in
                    // 组合键交给面板或文本编辑器，只有单独回车才发送。
                    if !press.modifiers.intersection([.shift, .command, .option, .control]).isEmpty {
                        return .ignored
                    }
                    // 中文输入法正在组字时，Return 属于输入法，不能拿来发送。
                    if let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
                       editor.hasMarkedText() {
                        return .ignored
                    }
                    guard !isReading else { return .ignored }
                    viewModel.send()
                    return .handled
                }

            Button {
                // 从面板里点麦克风时沿用眼前的选区。
                viewModel.beginVoice(captureSelection: false, trigger: .microphoneButton)
            } label: {
                Image(systemName: "mic")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(IconButtonStyle())
            .foregroundStyle(KOKColor.inkSecondary)
            .disabled(viewModel.checkingSelection)
            .help("语音提问，使用面板中的材料")
            .accessibilityLabel("语音提问")

            Button {
                if isBusy {
                    viewModel.stop()
                } else {
                    viewModel.send()
                }
            } label: {
                Image(systemName: isBusy ? "stop.fill" : "arrow.up")
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
            }
            .buttonStyle(KOKSendButtonStyle(isActive: isBusy || viewModel.canSend))
            .disabled(!isBusy && !viewModel.canSend)
            .help(isBusy ? "停止生成" : "回车发送，⇧↵ 换行")
            .accessibilityLabel(isBusy ? "停止生成" : "发送")
            .kokAnimation(KOKMotion.state, value: isBusy)
        }
        .padding(4)
        .background(
            KOKColor.surface,
            in: RoundedRectangle(cornerRadius: KOKRadius.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KOKRadius.control, style: .continuous)
                .stroke(
                    inputFocused ? KOKColor.borderStrong : KOKColor.hairline,
                    lineWidth: 1
                )
        )
        .shadow(
            color: KOKColor.cardShadow,
            radius: 2,
            y: 1
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .kokAnimation(KOKMotion.feedback, value: inputFocused)
    }

    // MARK: - 上下文 / 聆听

    private var selectionStatus: some View {
        HStack(spacing: 7) {
            if viewModel.checkingSelection {
                ProgressView().controlSize(.small)
                Text("正在读取选区…")
            } else {
                Image(systemName: viewModel.context?.image == nil ? "viewfinder" : "eye")
                    .accessibilityHidden(true)
                Text(viewModel.selectionHint ?? "").lineLimit(2)
                Spacer(minLength: 0)
            }
        }
        .font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
        .padding(.horizontal, 16).padding(.vertical, 5)
    }

    private var contextBar: some View {
        Group {
            if let context = viewModel.context {
                // 每个上下文一块 chip，各自带一个小 ✕：可以只移除图片、或只移除选中文本。
                // 点按提问或待确认的语音会在输入框上方展示本次选区。
                HStack(spacing: 6) {
                    if let image = context.image {
                        HStack(spacing: 2) {
                            Button { viewModel.preview(image) } label: {
                                HStack(spacing: 6) {
                                    AttachmentThumbnail(image: image, maxSide: 44)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Label("已带入\(context.text == nil ? (context.label ?? "图片") : "图片")", systemImage: "checkmark.circle.fill")
                                            .foregroundStyle(KOKColor.ink).lineLimit(1)
                                        Text("\(image.dimensionText) · \(image.sizeText)").lineLimit(1)
                                            .foregroundStyle(KOKColor.inkSecondary)
                                    }.font(KOKType.caption)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .background(
                                    KOKColor.surface,
                                    in: RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous)
                                        .stroke(KOKColor.hairline, lineWidth: 1)
                                )
                            }
                            .buttonStyle(IconButtonStyle())
                            .help("点击预览这张图片")

                            Button { viewModel.removeContextImage() } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(KOKColor.inkMuted)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(IconButtonStyle())
                            .help("只移除这张图片")
                            .accessibilityLabel("移除图片")
                        }
                        .transition(bannerTransition)
                    }
                    if let text = context.text {
                        HStack(spacing: 2) {
                            contextChip(
                                icon: "doc.text",
                                text: (context.image == nil ? context.label : nil) ?? "选中文本 \(text.count) 字\(context.truncated ? "（已截断）" : "")"
                            )
                            Button { viewModel.removeContextText() } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(KOKColor.inkMuted)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(IconButtonStyle())
                            .help("只移除这段选中文本")
                            .accessibilityLabel("移除选中文本")
                        }
                        .transition(bannerTransition)
                    }

                    Spacer(minLength: 0)

                    if context.image != nil && context.text != nil {
                        Button { viewModel.removeContext() } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(KOKColor.inkMuted)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(IconButtonStyle())
                        .help("全部移除")
                        .accessibilityLabel("移除全部上下文")
                        .transition(.opacity)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(KOKColor.surfaceSubtle.opacity(0.72))
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(KOKColor.hairline)
                        .frame(height: 1)
                }
                .kokAnimation(KOKMotion.state, value: context.text)
                .kokAnimation(KOKMotion.state, value: context.image != nil)
            }
        }
    }

    private func contextChip(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(KOKColor.inkSecondary)
            Text(text)
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.ink)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            KOKColor.surface,
            in: RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous)
                .stroke(KOKColor.hairline, lineWidth: 1)
        )
        .help(text)
    }

    @ViewBuilder
    private func voiceErrorBanner(_ text: String) -> some View {
        if VoiceQuotaRecovery.isExhausted(text) {
            VStack(alignment: .leading, spacing: 4) {
                noticeBar(icon: "mic.slash.fill", text: "内置语音额度已用完，可切换识别方式后重试。",
                          tint: KOKColor.warning, actionTitle: "查看额度",
                          action: { viewModel.requestOpenEngineSettings() })
                Button("使用系统识别") {
                    VoiceQuotaRecovery.useSystem()
                    viewModel.voiceError = nil
                }.buttonStyle(KOKLinkButtonStyle())
            }
        } else {
            noticeBar(
                icon: "mic.slash.fill", text: text, tint: KOKColor.warning,
                actionTitle: viewModel.voiceErrorIsPermission ? "去授权" : nil,
                action: viewModel.voiceErrorIsPermission ? { viewModel.requestVoicePermission() } : nil
            )
        }
    }

    private func focusInput() {
        DispatchQueue.main.async {
            guard !viewModel.checkingSelection, !isReading || viewModel.captureHint == nil else { return }
            inputFocused = true
        }
    }
}

// MARK: - 图标按钮样式

/// 面板里的自定义按钮统一用它。
/// macOS 用户靠 hover 判断「这里能不能点」，而 `.plain` 在毛玻璃背景上
/// 完全没有反馈，看起来像静态文本。
struct IconButtonStyle: ButtonStyle {
    /// 保留给固定深色 chrome 的调用方；主面板已随系统外观，使用默认的动态 hover 填充。
    var chrome = false

    func makeBody(configuration: Configuration) -> some View {
        Highlight(configuration: configuration, chrome: chrome)
    }

    private struct Highlight: View {
        let configuration: Configuration
        let chrome: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous)
                        .fill(
                            configuration.isPressed
                                ? (chrome ? KOKColor.chromeFillStrong : KOKColor.pressedFill)
                                : (hovering ? (chrome ? KOKColor.chromeFill : KOKColor.hoverFill) : .clear)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous))
                .onHover { if hovering != $0 { hovering = $0 } }
                .kokAnimation(KOKMotion.feedback, value: hovering)
                .kokAnimation(KOKMotion.feedback, value: configuration.isPressed)
        }
    }
}

// MARK: - 单条消息

struct MessageRow: View {
    let message: ChatMessage
    var standalone = false
    let isStreaming: Bool
    let failure: TranslationCard.Failure?
    /// 当前动作的结果卡片（历史翻译卡片收紧边距，已有操作全部保留）
    let isCurrentTransform: Bool
    let isSpeakingSource: Bool
    let isSpeakingResult: Bool
    let onCopy: (String) -> Bool
    let onPreview: (ImageAttachment) -> Void
    let onReplace: () -> Void
    /// 把这条回答插回来源 App 的光标处
    let onApply: () -> Void
    /// 带着原文与译文继续提问
    let onAskFollowUp: () -> Void
    let onRetranslate: () -> Void
    let onSpeakSource: () -> Void
    let onSpeakResult: () -> Void

    /// 就地反馈：点哪个按钮就在哪个按钮上显示「已复制」
    @State private var copied = false
    @State private var copiedToken = 0
    @State private var showsQuote = false

    /// 仅折叠 userMessage 单独添加的引用段，不按用户正文里的关键词猜测。
    private var quotedQuestion: (quote: String, question: String)? {
        guard message.parts.count >= 2,
              case .text(let prefix) = message.parts[message.parts.count - 2],
              case .text(let question) = message.parts.last,
              prefix.hasPrefix("【选中内容"), prefix.hasSuffix("\n\n") else { return nil }
        return (prefix.trimmingCharacters(in: .whitespacesAndNewlines), question)
    }

    @ViewBuilder private var questionText: some View {
        if let pair = quotedQuestion {
            VStack(alignment: .leading, spacing: 5) {
                Button { showsQuote.toggle() } label: {
                    Label(pair.quote.contains("\n【原文】\n") ? "原文与译文" : "引用的文字",
                          systemImage: showsQuote ? "chevron.up" : "chevron.down")
                        .font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityValue(showsQuote ? "已展开" : "已收起")
                if showsQuote { Text(pair.quote).font(KOKType.caption).textSelection(.enabled) }
                Text(pair.question).textSelection(.enabled)
            }
        } else {
            Text(message.content).textSelection(.enabled)
        }
    }

    var body: some View {
        Group {
            switch message.role {
            case .user:
                HStack {
                    Spacer(minLength: 40)
                    VStack(alignment: .trailing, spacing: 4) {
                    let attachments = message.parts.compactMap { part -> ImageAttachment? in
                        if case .image(let image) = part { return image }
                        return nil
                    }
                    ForEach(Array(attachments.enumerated()), id: \.offset) { _, attachment in
                        VStack(alignment: .trailing, spacing: 3) {
                            AttachmentThumbnail(image: attachment, maxSide: 190) {
                                onPreview(attachment)
                            }
                            Text("参考图 \(attachment.dimensionText) · \(attachment.sizeText)")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkSecondary)
                        }
                    }
                    if !message.content.isEmpty {
                        questionText
                            .font(KOKType.bubble)
                            .foregroundStyle(KOKColor.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                UnevenRoundedRectangle(
                                    topLeadingRadius: KOKRadius.card,
                                    bottomLeadingRadius: KOKRadius.card,
                                    bottomTrailingRadius: 4,
                                    topTrailingRadius: KOKRadius.card,
                                    style: .continuous
                                )
                                .fill(KOKColor.bubbleFill)
                            )
                            .overlay(
                                UnevenRoundedRectangle(
                                    topLeadingRadius: KOKRadius.card,
                                    bottomLeadingRadius: KOKRadius.card,
                                    bottomTrailingRadius: 4,
                                    topTrailingRadius: KOKRadius.card,
                                    style: .continuous
                                )
                                .stroke(KOKColor.hairline, lineWidth: 1)
                            )
                    }
                    }
                }

            case .assistant:
                if message.transformSource != nil {
                    TranslationCard(
                        message: message, isStreaming: isStreaming, isCurrent: isCurrentTransform,
                        isSpeakingSource: isSpeakingSource, isSpeakingResult: isSpeakingResult,
                        failure: failure, onCopy: { copy(message.content) }, copied: copied,
                        onReplace: onReplace, onAskFollowUp: onAskFollowUp, onRetranslate: onRetranslate,
                        onSpeakSource: onSpeakSource, onSpeakResult: onSpeakResult, standalone: standalone
                    )
                } else {
                    assistantRow
                }

            case .system:
                EmptyView()
            }
        }
        .task(id: copiedToken) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            copied = false
        }
    }

    private func copy(_ text: String) {
        guard onCopy(text) else { return }
        copied = true
        copiedToken += 1
        KOKAccessibility.announce("已复制")
    }

    private func copyButton(_ text: String) -> some View {
        Button {
            copy(text)
        } label: {
            Label(copied ? "已复制" : "复制",
                  systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(KOKType.caption)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .frame(minWidth: 56, alignment: .leading)
        }
        .buttonStyle(IconButtonStyle())
        .foregroundStyle(copied ? KOKColor.success : KOKColor.inkSecondary)
        .kokAnimation(KOKMotion.state, value: copied)
    }

    // MARK: - 普通助手回复

    private var assistantRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            if message.content.isEmpty && !message.hasGeneratedImage {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.5)
                    Text("正在思考…")
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.inkSecondary)
                }
            } else {
                if !message.content.isEmpty {
                    MarkdownText(raw: message.content)

                    if message.incomplete {
                        // 流式中途退出 / 中断的回答：必须写出来，
                        // 否则用户会把半截内容当成完整答案
                        Label("内容不完整", systemImage: "exclamationmark.triangle.fill")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.warning)
                    }

                    if !isStreaming && message.canCopyContent {
                        HStack(spacing: 8) {
                            // 这一轮没有选区时，回答可以插回来源 App 的光标处：
                            // 粘贴不会覆盖任何东西，所以敢做成主动作。
                            if message.canApplyReply {
                                Button { onApply() } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "text.cursor")
                                            .font(.system(size: 10, weight: .semibold))
                                        Text("插入光标")
                                        KOKKeyCap(text: "⌘↩")
                                    }
                                }
                                .buttonStyle(KOKPrimaryButtonStyle(height: 26))
                                .help("插回来源 App 的光标处（⌘↩）；可在原 App 按 ⌘Z 撤销")
                                .accessibilityLabel("插入光标")
                            }
                            copyButton(message.content)
                            Spacer(minLength: 0)
                        }
                    }
                }

                let images = message.parts.compactMap { part -> GeneratedImage? in
                    if case .generatedImage(let image) = part { return image }
                    return nil
                }
                ForEach(Array(images.enumerated()), id: \.element.fileURL) { _, image in
                    GeneratedImageView(image: image)
                }

            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 轻量 Markdown（标题、列表、代码块与行内格式）

struct MarkdownText: View {
    let raw: String

    enum Block: Equatable {
        case text(String)
        case heading(String)
        case code(language: String?, content: String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let text):
                    Text(attributed(text))
                        .font(KOKType.body)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                case .heading(let text):
                    Text(attributed(text))
                        .font(KOKType.title)
                        .foregroundStyle(KOKColor.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                case .code(let language, let content):
                    CodeBlock(language: language, content: content)
                }
            }
        }
    }

    private func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    /// 按 ``` 围栏切块。流式输出时围栏可能还没闭合，此时按代码块处理。
    var blocks: [Block] {
        var result: [Block] = []
        var buffer = ""
        var language: String?
        var inCode = false

        func flush() {
            if inCode {
                result.append(.code(language: language, content: buffer))
            } else {
                let text = buffer.trimmingCharacters(in: .newlines)
                if !text.isEmpty { result.append(.text(text)) }
            }
            buffer = ""
        }

        for line in raw.components(separatedBy: "\n") {
            if line.hasPrefix("```") {
                flush()
                let lang = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                language = lang.isEmpty ? nil : lang
                inCode.toggle()
                continue
            }
            if !inCode {
                let depth = line.prefix(while: { $0 == "#" }).count
                if (1...6).contains(depth), line.dropFirst(depth).first == " " {
                    let heading = line.dropFirst(depth).trimmingCharacters(in: .whitespaces)
                    if !heading.isEmpty {
                        flush()
                        result.append(.heading(heading))
                        continue
                    }
                }
                if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    buffer += "• " + line.dropFirst(2) + "\n"
                    continue
                }
            }
            buffer += line + "\n"
        }
        flush()
        return result
    }
}

// MARK: - 代码块

struct CodeBlock: View {
    let language: String?
    let content: String

    @State private var copied = false
    @State private var copiedToken = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "code")
                    .font(KOKType.label)
                    .foregroundStyle(KOKColor.inkSecondary)

                Spacer()

                Button {
                    guard KOKClipboard.copy(content) else { return }
                    copied = true
                    copiedToken += 1
                    KOKAccessibility.announce("已复制")
                } label: {
                    Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(KOKType.caption)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                }
                .buttonStyle(IconButtonStyle())
                .foregroundStyle(copied ? KOKColor.success : KOKColor.inkSecondary)
                .kokAnimation(KOKMotion.state, value: copied)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(KOKColor.codeHeader)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(content)
                    .font(KOKType.code)
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .background(KOKColor.codeBackground)
        .clipShape(RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous)
                .stroke(KOKColor.hairline, lineWidth: 1)
        )
        .task(id: copiedToken) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}

// MARK: - 附件缩略图 + 预览

/// 上下文里那张图的小缩略图。onTap 为 nil 时不可点（嵌在别的可点区域里时用）。
struct AttachmentThumbnail: View {
    let image: ImageAttachment
    var maxSide: CGFloat = 160
    var showsBorder = true
    var onTap: (() -> Void)?

    @State private var nsImage: NSImage?

    var body: some View {
        Group {
            if let onTap {
                base
                    .onTapGesture { onTap() }
                    .help("点击预览这张图片")
            } else {
                base
            }
        }
        .onChange(of: image, initial: true) { _, item in nsImage = item.previewImage }
    }

    private var base: some View {
        Group {
            if let nsImage {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous)
                    .fill(KOKColor.surfaceSubtle)
                    .overlay(
                        Image(systemName: "photo")
                            .font(.system(size: 12))
                            .foregroundStyle(KOKColor.inkSecondary)
                    )
            }
        }
        .aspectRatio(CGFloat(max(1, image.width)) / CGFloat(max(1, image.height)), contentMode: .fit)
        .frame(maxWidth: maxSide, maxHeight: maxSide)
        .clipShape(RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous)
                .stroke(showsBorder ? KOKColor.hairline : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous))
    }
}

/// 附件大图预览：盖在面板上，点背景 / Esc / 关闭按钮退出。
/// 面板本身拿不到系统的 Quick Look，这里自己实现一个够用的版本。
struct ImagePreviewOverlay: View {
    let image: ImageAttachment
    let onClose: () -> Void

    @State private var nsImage: NSImage?

    var body: some View {
        ZStack {
            // 遮罩随系统外观解析；预览卡跟随动态纸面，不再固定深色。
            KOKColor.chromeScrim
                .contentShape(Rectangle())
                .onTapGesture { onClose() }

            VStack(spacing: 10) {
                Group {
                    if let nsImage {
                        Image(nsImage: nsImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        ProgressView().scaleEffect(0.6)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack(spacing: 12) {
                    Text("\(image.dimensionText) · \(image.sizeText)")
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.inkSecondary)

                    Spacer(minLength: 0)

                    Button { copyImage() } label: {
                        Label("复制", systemImage: "doc.on.doc").font(KOKType.caption)
                    }
                    .buttonStyle(IconButtonStyle())
                    .foregroundStyle(KOKColor.inkSecondary)
                    .help("复制到剪贴板")

                    Button { saveImage() } label: {
                        Label("保存", systemImage: "square.and.arrow.down").font(KOKType.caption)
                    }
                    .buttonStyle(IconButtonStyle())
                    .foregroundStyle(KOKColor.inkSecondary)
                    .help("另存为…")

                    Button { openImage() } label: {
                        Label("打开", systemImage: "arrow.up.forward.app").font(KOKType.caption)
                    }
                    .buttonStyle(IconButtonStyle())
                    .foregroundStyle(KOKColor.inkSecondary)
                    .help("用默认应用打开")

                    Button { onClose() } label: {
                        Label("关闭", systemImage: "xmark").font(KOKType.caption)
                    }
                    .buttonStyle(IconButtonStyle())
                    .foregroundStyle(KOKColor.inkSecondary)
                    .help("关闭预览 (Esc)")
                }
            }
            .padding(12)
            .background(
                KOKColor.surface,
                in: RoundedRectangle(cornerRadius: KOKRadius.window, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: KOKRadius.window, style: .continuous)
                    .stroke(KOKColor.hairline, lineWidth: 1)
            )
            .shadow(color: KOKColor.windowShadow, radius: 18, y: 8)
            .padding(18)
        }
        .onChange(of: image, initial: true) { _, item in nsImage = item.previewImage }
    }

    private func copyImage() {
        guard let data = image.pngData ?? image.rawData else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(data, forType: .png)
        // 记下这是 KoK 自己写的图片：之后按住 ⌘3 时只认自己写的这一张
        ClipboardImageProvenance.noteWrite(to: pasteboard, label: "图片")
    }

    private func saveImage() {
        guard let data = image.rawData else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "kok-附件-\(Int(Date().timeIntervalSince1970)).\(image.fileExtension)"
        let ext = image.fileExtension
        if let type = UTType(filenameExtension: ext) {
            panel.allowedContentTypes = [type]
        }
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            try? data.write(to: url)
        }
    }

    /// 写一份到临时目录再用默认应用打开——附件只在内存里，没有现成文件路径
    private func openImage() {
        guard let data = image.rawData else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-attachment-\(UUID().uuidString).\(image.fileExtension)")
        guard (try? data.write(to: url)) != nil else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - 生成结果图片卡片

struct GeneratedImageView: View {
    let image: GeneratedImage

    /// 缩略显示尺寸：按图片真实宽高比算出来，**不用 maxWidth 的容器**。
    /// 之前用 `.frame(maxWidth: 340, maxHeight: 340)`，竖版图会被塞进 340pt 宽的框里、
    /// 右边留出一条空白，看起来像布局坏了。
    private var displaySize: CGSize {
        let maxSide: CGFloat = 340
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard w > 0, h > 0 else { return CGSize(width: maxSide, height: maxSide) }
        let scale = min(maxSide / w, maxSide / h, 1)   // 只缩小，不放大
        return CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let nsImage = NSImage(contentsOf: image.fileURL) {
                Image(nsImage: nsImage)
                    .resizable()
                    .frame(width: displaySize.width, height: displaySize.height)
                    .cornerRadius(KOKRadius.chip)
                    .overlay(
                        RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous)
                            .stroke(KOKColor.hairline, lineWidth: 1)
                    )
                    .onTapGesture {
                        NSWorkspace.shared.open(image.fileURL)
                    }
                    .help("点击用默认应用打开原图")
            } else {
                Text("图片加载失败")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
            }

            // 操作按钮左对齐（与变换卡片的「复制 / 替换」在同一条基线），
            // 尺寸信息放到右侧
            HStack(spacing: 12) {
                Button { copyToPasteboard() } label: {
                    Label("复制", systemImage: "doc.on.doc").font(KOKType.caption)
                }
                .buttonStyle(IconButtonStyle())
                .foregroundStyle(KOKColor.inkSecondary)
                .help("复制原图到剪贴板")

                Button { saveToDownloads() } label: {
                    Label("保存", systemImage: "square.and.arrow.down").font(KOKType.caption)
                }
                .buttonStyle(IconButtonStyle())
                .foregroundStyle(KOKColor.inkSecondary)
                .help("保存到「下载」文件夹")

                Button {
                    NSWorkspace.shared.open(image.fileURL)
                } label: {
                    Label("打开", systemImage: "eye").font(KOKType.caption)
                }
                .buttonStyle(IconButtonStyle())
                .foregroundStyle(KOKColor.inkSecondary)
                .help("用默认应用打开原图")

                Spacer(minLength: 0)

                Text("\(image.dimensionText) · \(image.sizeText)")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func copyToPasteboard() {
        guard let data = try? Data(contentsOf: image.fileURL) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(data, forType: .png)
        // 同上：记为 KoK 自己写的图片
        ClipboardImageProvenance.noteWrite(to: pasteboard, label: "图片")
    }

    private func saveToDownloads() {
        guard let data = try? Data(contentsOf: image.fileURL) else { return }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "kok-\(Int(Date().timeIntervalSince1970)).png"
        panel.allowedContentTypes = [.png]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            try? data.write(to: url)
        }
    }
}

// MARK: - 翻译历史弹出框

struct HistoryPopover: View {
    @ObservedObject var viewModel: ChatViewModel
    @Binding var isPresented: Bool
    /// 点了「清空」之后进入二次确认：写清楚要删多少条、多少张图
    @State private var confirmingClear = false
    @State private var query = ""

    private var imageCount: Int { viewModel.history.filter(\.isImage).count }

    var body: some View {
        Group {
            if let detail = viewModel.historyDetail {
                // 点了一条先看详情：原文、译文、引擎、时间都在这里；
                // 复制 / 重新生成是详情里的显式按钮，不会一点就自动跑
                HistoryDetailView(record: detail, viewModel: viewModel) {
                    isPresented = false
                }
            } else {
                listView
            }
        }
        .frame(width: 340, height: 320)
        // 不用系统 popover 材质：它会随桌面与外观变化，和面板的纸面内容对不上。
        .background(KOKColor.surface)
        .onDisappear { viewModel.closeHistoryRecord() }
    }

    private var listView: some View {
        let records = PersonalSearch.results(viewModel.history, matching: query)
        let filtering = PersonalSearch.hasQuery(query)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("结果历史")
                    .font(KOKType.title)
                    .foregroundStyle(KOKColor.ink)
                Text(filtering ? "\(records.count) / \(viewModel.history.count) 条" : "最近 100 条")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                Spacer()
                if confirmingClear {
                    Button("取消") { confirmingClear = false }
                        .buttonStyle(IconButtonStyle())
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.inkSecondary)
                } else if !viewModel.history.isEmpty && !filtering {
                    Button("清空") { confirmingClear = true }
                        .buttonStyle(IconButtonStyle())
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.danger)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)

            if !confirmingClear && !viewModel.history.isEmpty {
                PersonalSearchField(placeholder: "搜索原文、结果或服务…", text: $query,
                                    accessibilityLabel: "搜索结果历史", clearLabel: "清除结果搜索")
                    .padding(.horizontal, 12).padding(.bottom, 10)
            }
            if confirmingClear {
                VStack(alignment: .leading, spacing: 6) {
                    Text("将删除 \(viewModel.history.count) 条记录和 \(imageCount) 张图片。删除后 3 秒内可以撤销。")
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("取消") { confirmingClear = false }
                            .controlSize(.small)
                        Button("确认清空", role: .destructive) {
                            viewModel.clearHistory()
                            confirmingClear = false
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }

            Divider()

            if viewModel.resultStore.canUndoClear {
                HStack(spacing: 8) {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(KOKColor.warning)
                    Text("已清空 \(viewModel.resultStore.pendingClearCount) 条记录")
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.ink)
                    Spacer()
                    Button("撤销") { viewModel.undoClearHistory() }
                        .buttonStyle(IconButtonStyle())
                        .font(KOKType.caption)
                        .foregroundStyle(KOKAccent.strong)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(KOKColor.warning.opacity(0.08))

                Divider()
            }

            if records.isEmpty {
                VStack {
                    Spacer()
                    Text(filtering ? "没有匹配的结果" : "还没有结果")
                        .foregroundStyle(KOKColor.inkSecondary)
                        .font(KOKType.caption)
                    Text(filtering ? "试试减少关键词，或清除搜索" : "处理过的内容会自动留在这里")
                        .foregroundStyle(KOKColor.inkMuted)
                        .font(KOKType.caption)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(records) { record in
                            HistoryRow(record: record, viewModel: viewModel)
                            Divider().padding(.leading, 12)
                        }
                    }
                }.id(query)
            }
        }
        .onChange(of: viewModel.history.isEmpty) { _, empty in
            if empty { query = ""; confirmingClear = false }
        }
    }
}

/// 一条结果：点一下先看详情（不触发模型调用）；右侧按钮可复制 / 删除
struct HistoryRow: View {
    let record: ResultStore.Record
    @ObservedObject var viewModel: ChatViewModel

    @State private var copied = false
    @State private var copiedToken = 0
    @State private var confirmingDelete = false

    private var copyText: String {
        record.outputText.isEmpty ? record.sourceText : record.outputText
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: record.kind.icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(KOKColor.inkSecondary)
                .frame(width: 16)
                .padding(.top, 2)

            // 整行点开详情：做成真正的 Button，而不是 onTapGesture ——
            // 后者键盘和 VoiceOver 都够不着，只能靠鼠标点。
            Button {
                openRecord()
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.sourceText.isEmpty ? "（无原文）" : record.sourceText)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .foregroundStyle(KOKColor.ink)

                    if record.isImage {
                        Text("点击预览 · 右键可在访达中显示")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkSecondary)
                    } else {
                        Text(record.outputText)
                            .font(KOKType.caption)
                            .lineLimit(1)
                            .foregroundStyle(KOKColor.inkSecondary)
                    }

                    HStack(spacing: 6) {
                        Text(record.kind.title)
                            .font(KOKType.caption.weight(.medium))
                            .foregroundStyle(KOKColor.inkSecondary)
                        Text(record.engineName)
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkSecondary)
                            .lineLimit(1)
                        Spacer()
                        Text(record.timestamp, style: .relative)
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                guard KOKClipboard.copy(copyText) else { return }
                copied = true
                copiedToken += 1
                KOKAccessibility.announce("已复制")
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(copied ? KOKColor.success : KOKColor.inkSecondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(IconButtonStyle())
            .help("复制结果")
            .accessibilityLabel(copied ? "已复制" : "复制结果")
            .disabled(copyText.isEmpty)
            .kokAnimation(KOKMotion.state, value: copied)

            Button {
                confirmingDelete = true
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(KOKColor.inkSecondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(IconButtonStyle())
            .help("删除这条")
            .accessibilityLabel("删除这条")
            .confirmationDialog(
                "删除这条结果？",
                isPresented: $confirmingDelete,
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    viewModel.deleteHistoryRecord(record.id)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会从结果历史中移除这条记录，删除后不能恢复。")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .task(id: copiedToken) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            copied = false
        }
    }

    /// 文字结果：先看详情（不触发模型调用，也不会自动替换 / 复制）；生图结果：打开原图
    private func openRecord() {
        if record.isImage {
            guard let url = viewModel.resultStore.imageURL(for: record) else { return }
            NSWorkspace.shared.open(url)
        } else {
            viewModel.openHistoryRecord(record)
        }
    }
}

/// 历史条目详情：完整原文 + 完整译文 + 引擎 + 时间。
/// 只有显式点了「复制结果」或「重新生成」才会执行对应动作。
struct HistoryDetailView: View {
    let record: ResultStore.Record
    @ObservedObject var viewModel: ChatViewModel
    let onDismissAfterRegenerate: () -> Void

    @State private var copied = false
    @State private var copiedToken = 0

    private var copyText: String {
        record.outputText.isEmpty ? record.sourceText : record.outputText
    }

    private var outputTitle: String {
        record.kind == .translate ? "译文" : "结果"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    viewModel.closeHistoryRecord()
                } label: {
                    Label("返回", systemImage: "chevron.left")
                        .font(KOKType.caption)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                }
                .buttonStyle(IconButtonStyle())
                .foregroundStyle(KOKAccent.strong)
                .help("回到结果历史列表")

                Spacer()

                Text(record.kind.title)
                    .font(KOKType.caption.weight(.medium))
                    .foregroundStyle(KOKColor.inkSecondary)
                Text(record.engineName)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .lineLimit(1)
                Text(record.timestamp, style: .relative)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("原文")
                            .font(KOKType.label)
                            .foregroundStyle(KOKColor.inkSecondary)
                        Text(record.sourceText.isEmpty ? "（无原文）" : record.sourceText)
                            .font(.system(size: 13))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(outputTitle)
                            .font(KOKType.label)
                            .foregroundStyle(KOKColor.inkSecondary)
                        Text(record.outputText.isEmpty ? "（无结果）" : record.outputText)
                            .font(KOKType.body)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(12)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Button {
                        guard KOKClipboard.copy(copyText) else { return }
                        copied = true
                        copiedToken += 1
                        KOKAccessibility.announce("已复制")
                    } label: {
                        Label(copied ? "已复制" : "复制结果", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(KOKType.caption)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(IconButtonStyle())
                    .foregroundStyle(copied ? KOKColor.success : KOKColor.inkSecondary)
                    .disabled(copyText.isEmpty)
                    .kokAnimation(KOKMotion.state, value: copied)

                    Spacer(minLength: 0)

                    Button {
                        viewModel.regenerateHistoryRecord(record)
                        onDismissAfterRegenerate()
                    } label: {
                        Label("重新生成", systemImage: "arrow.clockwise")
                            .font(KOKType.caption)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(IconButtonStyle())
                    .foregroundStyle(KOKAccent.strong)
                    .disabled(record.sourceText.isEmpty)
                }

                // 常驻可见的额度说明：tooltip 在 macOS 上不一定看得到
                Text("「重新生成」会用同一段原文再次调用模型（会再消耗一次额度）")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .task(id: copiedToken) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}
