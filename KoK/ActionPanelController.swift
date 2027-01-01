import AppKit
import Combine
import SwiftUI

@MainActor
final class ActionPanelController: PanelController {
    static let shared = ActionPanelController()
    override var preferredWidth: CGFloat { 480 }
    override var preferredHeight: CGFloat { 500 }
    override var minimumSize: NSSize { NSSize(width: 390, height: 340) }
    override var persistenceKey: String { "actions" }
    var openSettings: ((KoKAction?) -> Void)?
    private let model = ActionWorkspace()
    private let selectionOutline = SelectionOutline()
    static let trialSpeech = ActionSpeech()
    var recordingSpeech: Bool { model.speech.active || Self.trialSpeech.active }
    private var capture: Task<Void, Never>?
    private var invocation = UUID()
    private var hold: UUID?
    private var writing = false
    private var manualSize = false
    private var resizeTask: Task<Void, Never>?

    private override init() {
        super.init()
        makePanel()
        model.speech.canListen = { [weak self] in self?.panel?.isKeyWindow == true && self?.isVisible == true }
        panel?.isMovableByWindowBackground = true
        installContent(ActionWorkspaceView(model: model, close: { [weak self] in self?.hideWindow() },
            settings: { [weak self] draft in
                self?.hideWindow()
                self?.openSettings?(draft)
            }, replace: { [weak self] in self?.replace() }, resize: { [weak self] height in
                self?.fit(height)
            }))
        onEscape = { [weak self] in
            guard let self else { return }
            if self.model.speech.active { self.model.speech.cancel() }
            else { self.hideWindow() }
        }
        onKeyDown = { [weak self] event in
            guard let self, !self.model.speech.active else { return false }
            let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
            if modifiers == .command, event.keyCode == 9, self.model.run.phase == .idle, self.model.chosen?.isLocal != true {
                do {
                    if let reference = try ActionReference.read(.general) {
                        self.model.input.reference = reference
                        self.model.notice = nil
                        return true
                    }
                } catch {
                    self.model.notice = error.localizedDescription
                    return true
                }
            }
            if self.model.chosen == nil && !self.model.asking && self.model.searchFocused && modifiers.isEmpty {
                switch event.keyCode {
                case 125: self.model.move(1); return true
                case 126: self.model.move(-1); return true
                case 36, 76: if !event.isARepeat { self.model.chooseHighlighted() }; return true
                default: break
                }
            }
            if self.model.chosen == nil && !self.model.asking && self.model.questionFocused && modifiers.isEmpty &&
                (event.keyCode == 36 || event.keyCode == 76) {
                if !event.isARepeat { self.model.ask() }
                return true
            }
            if self.model.run.complete && event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command {
                if event.keyCode == 8 {
                    if let editor = self.panel?.firstResponder as? NSTextView, editor.selectedRange().length > 0 { return false }
                    self.model.copyResult()
                    return true
                }
                if event.keyCode == 36 || event.keyCode == 76 {
                    if !event.isARepeat { self.replace() }
                    return true
                }
            }
            return false
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // 首次授权时系统会临时取得焦点；结束录音后的收尾也不应被打断。
        if model.speech.phase == .listening {
            model.speech.cancel()
            model.notice = "已离开动作面板，听写已取消。"
        }
    }

    override func userDidResizePanel() {
        manualSize = true
        resizeTask?.cancel()
    }

    private func fit(_ height: CGFloat?) {
        resizeTask?.cancel()
        guard !manualSize else { return }
        resizeTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
            guard let self, !manualSize, isVisible, (panel as? FloatingPanel)?.isResizingFromEdge != true else { return }
            let target = height.map { min(544, max(244, ceil($0))) } ?? preferredHeight
            setPanelHeight(target, animated: true)
        }
    }

    private var canPresent: Bool {
        let chat = ChatPanelController.shared
        return !writing && !recordingSpeech && !VoiceTypingController.shared.isActive && !ScreenshotCapture.isActive
            && !LongScreenshotController.shared.isActive && !chat.hasPendingChatPress
            && !chat.viewModel.isListening && !chat.viewModel.isTranscribing
            && !HotKeyManager.shared.isRecording
    }

    func showManual(recipe: Bool = false) {
        guard canPresent else { return }
        if model.run.busy { panel?.makeKeyAndOrderFront(nil); return }
        hideWindow()
        if recipe {
            present(input: ActionInput(text: "确认设计稿\n\n整理素材\n确认设计稿\n发出邀请"), action: nil, hint: "示例 · 按回车试一试，不会改动原文")
            model.searching = true
            model.query = "去空行、去重、加序号"
            model.highlight = model.choices.count
            return
        }
        present(input: ActionInput(text: "我们这边就是想问一下，之前说的那份设计稿，这周五之前方便发我一份吗？"), action: nil, hint: "示例文字 · 可以修改后再运行")
    }

    /// 已经在 KoK 内的文本无需再模拟复制，也不能继承原来窗口的写回权限。
    func offer(_ text: String, source: String) {
        guard canPresent, !text.isEmpty else { return }
        if model.run.busy {
            panel?.makeKeyAndOrderFront(nil)
            return
        }
        hideWindow()
        present(input: ActionInput(text: text), action: nil, hint: "来自\(source) · 可以提问或选择动作")
    }

    /// 在动作面板按提问键时，使用这里已经展示的材料，避免复制 KoK 自己的控件。
    var questionDraft: (SelectionProvider.Capture, String)? {
        guard panel?.isKeyWindow == true, model.chosen == nil, !model.asking, !model.speech.active,
              !model.searching, model.run.phase == .idle, model.input.text.count <= SelectionProvider.maxTextLength else { return nil }
        return (.init(text: model.hasText ? model.input.text : nil, image: model.input.reference?.attachment), model.question)
    }

    func showEmpty() {
        guard canPresent else { return }
        if isVisible { panel?.makeKeyAndOrderFront(nil); return }
        hideWindow()
        present(input: ActionInput(), action: nil, hint: nil)
    }

    func offerScreenshot(_ shot: ScreenshotRenderedImage) {
        guard canPresent, !model.run.busy else {
            StatusToast.shared.show(message: "请先结束当前任务，再带入截图。", systemImage: "info.circle")
            return
        }
        do {
            let reference = try ActionReference(data: shot.pngData)
            hideWindow()
            present(input: ActionInput(reference: reference), action: nil, hint: nil)
        } catch {
            StatusToast.shared.show(message: error.localizedDescription, systemImage: "exclamationmark.triangle")
        }
    }

    private func captureScreenshot(for action: KoKAction) {
        let token = UUID()
        invocation = token
        capture = Task { [weak self] in
            guard let self else { return }
            defer { if invocation == token { capture = nil } }
            do {
                guard case .reference(let shot) = try await ScreenshotCapture.captureWithEditor(forReference: true),
                      invocation == token, canPresent, ActionStore.shared.actions.contains(action) else { return }
                let reference = try ActionReference(data: shot.pngData)
                present(input: ActionInput(reference: reference), action: action, hint: nil)
            } catch ScreenshotCapture.CaptureError.cancelled { }
            catch {
                guard invocation == token else { return }
                present(input: ActionInput(), action: action, hint: error.localizedDescription)
            }
        }
    }

    func releaseHold(cancelled: Bool) {
        guard let token = hold, token == invocation else { return }
        hold = nil
        if capture != nil {
            capture?.cancel()
            capture = nil
            invocation = UUID()
            if !cancelled {
                StatusToast.shared.show(message: "请按住到出现听写提示后再说话。", systemImage: "mic")
            }
            return
        }
        guard model.speech.active else { return }
        if cancelled || model.speech.phase == .preparing {
            model.speech.cancel()
            model.notice = cancelled ? "已取消口述。" : "麦克风还未就绪，请按住到出现听写提示。"
        } else if model.speech.phase == .listening {
            model.speech.finish()
        }
    }

    private func startHold(_ token: UUID) {
        guard hold == token, token == invocation, isVisible, canPresent else { return }
        model.speech.start(.instruction) { [weak self] _, text, warning in
            guard let self, self.invocation == token else { return }
            self.hold = nil
            self.model.applySpokenIntent(text, warning: warning)
        }
    }

    func invoke(id: UUID?, holding: Bool = false) {
        guard canPresent else { return }
        if isVisible, panel?.isKeyWindow == true && NSApp.isActive {
            // 在面板内沿用已经核对的材料。绝不模拟复制、自动提交或把结果当成新选区。
            guard model.stageShortcut(id: id), holding else { return }
            hold = invocation
            startHold(invocation)
            return
        }
        if isVisible { hideWindow() }
        guard capture == nil else { return }
        let action = ActionStore.shared.actions.first { $0.id == id && $0.isEnabled }
        guard id == nil || action != nil else { return }
        if let action, action.guidance == .screenshot {
            captureScreenshot(for: action)
            return
        }
        // 图片快捷键明确读取已复制的位图，不模拟 ⌘C，也不尝试获取文字选区。
        if let action, action.tool?.needsImage == true {
            present(input: ActionInput(), action: action, hint: nil, direct: true)
            return
        }
        let source = NSWorkspace.shared.frontmostApplication
        let selectionRequest = action?.isLocal == true ? nil : source.map { PointedSelection.shared.request(for: $0) }
        let expectedService = action?.isLocal == true ? nil : EngineManager.shared.selectedChatEngine
        let token = UUID()
        invocation = token
        hold = holding ? token : nil
        capture = Task { [weak self] in
            guard let self else { return }
            defer { if self.invocation == token { self.capture = nil } }
            do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
            guard self.canPresent, let source, NSWorkspace.shared.frontmostApplication == source else { return }
            if source.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                let shot = action?.isLocal == true ? nil : PointedSelection.shared.takePreparedImage()
                if let shot, let ref = shot.actionReference {
                    self.present(input: ActionInput(reference: ref), action: action, hint: nil)
                    if holding { self.startHold(token) }
                    return
                }
                self.present(input: ActionInput(), action: action, hint: shot?.questionHint ?? action?.tool?.guide)
                if holding { self.startHold(token) }
                return
            }
            let selection = action?.isLocal == true
                ? await SelectionProvider.capture(textOnly: true, forAction: true)
                : await PointedSelection.shared.capture(from: source, forAction: true, request: selectionRequest)
            guard self.invocation == token, !Task.isCancelled, self.canPresent,
                  NSWorkspace.shared.frontmostApplication == source else { return }
            if let action, !ActionStore.shared.actions.contains(action) { return }
            var input = ActionInput(capture: selection)
            var hint: String?
            if selection.truncated { hint = "选区超过 20,000 字，未处理。请缩短后再试。" }
            else if selection.failure == .secure { hint = "安全输入期间无法读取选区。" }
            else if selection.failure == .permission { hint = "读取选区需要辅助功能权限，也可以手动粘贴。" }
            else if selection.failure == .screenPermission { hint = "识别到图片，读取画面需要屏幕录制权限。也可以直接粘贴图片。" }
            else if [.unreadableImage, .invalidCopy, .multipleImages, .movingImage, .clipboardChanged, .rightClickMiss].contains(selection.failure) {
                hint = selection.questionHint
            }
            else if (selection.sourceApp != source && input.reference == nil) || selection.failure == .focusChanged {
                input = ActionInput(); hint = "来源已变化，未处理。请重新选择或粘贴。"
            } else if selection.failure == .unsupported {
                hint = "无法读取选区，请粘贴文字或选择一张本地图片。"
            } else if input.reference == nil && input.text.isEmpty { hint = action?.tool?.guide ?? "没有读到选区，可输入文字或添加参考图。" }
            let verified = input.reference == nil && action != nil && hint == nil && (action?.isLocal == true || expectedService == EngineManager.shared.selectedChatEngine)
                && WriteBackTarget.verifiesSelection(input.text, in: source)
            guard NSWorkspace.shared.frontmostApplication == source else { return }
            if action != nil && hint == nil && !verified && input.reference == nil { hint = "请先核对获取的文字，再运行。" }
            self.present(input: input, action: action, hint: hint, direct: verified && !holding)
            if input.reference != nil { self.selectionOutline.show(selection.screenRect) }
            if holding && selection.failure != .secure && selection.failure != .focusChanged && !selection.truncated {
                self.startHold(token)
            }
        }
    }

    private func present(input: ActionInput, action: KoKAction?, hint: String?, direct: Bool = false) {
        let chat = ChatPanelController.shared
        if chat.isVisible { chat.hideWindow() }
        manualSize = false
        setPanelHeight(preferredHeight)
        model.prepare(input: input, action: action, hint: hint)
        showWindow()
        // 图片快捷键只处理本机剪贴板。直接发送文字还需要再次核实选区。
        if let action, direct, hint == nil { model.select(action) }
    }

    override func hideWindow() {
        guard !writing else { return }
        selectionOutline.hide()
        resizeTask?.cancel()
        invocation = UUID()
        hold = nil
        capture?.cancel(); capture = nil
        model.clear()
        if isVisible { super.hideWindow() } else { stopMonitors() }
    }

    private func replace() {
        guard !writing, isVisible, let action = model.chosen,
              ActionStore.shared.actions.contains(action),
              let target = model.input.replacement(for: action, complete: model.run.complete) else { return }
        let result = model.run.output
        writing = true
        super.hideWindow()
        Task { [weak self] in
            guard let self else { return }
            let status = await WriteBack.write(result, into: target.app, mode: .replaceSelection, origin: target)
            self.writing = false
            if status == .written {
                self.model.clear()
                KOKAccessibility.announce("已写回原处")
            } else {
                self.model.input = ActionInput(text: self.model.input.text)
                self.model.notice = "无法确认原选区，未替换。结果仍在这里，可手动复制。"
                self.showWindow()
            }
        }
    }
}

@MainActor
final class ActionWorkspace: ObservableObject {
    let run: ActionRun
    let speech = ActionSpeech()
    let store: ActionStore
    @Published var input = ActionInput()
    @Published var chosen: KoKAction?
    @Published var intent = ""
    @Published var question = ""
    @Published private(set) var asking = false
    @Published var searching = false
    @Published var editingText = false
    var hasText: Bool { !input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasContext: Bool { hasText || input.reference != nil }
    var canAsk: Bool {
        !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            question.count <= 4000 && !searching && !run.busy && !run.complete && !speech.active
    }

    func ask() {
        guard canAsk, chosen == nil else { return }
        notice = nil
        copied = false
        asking = true
        run.ask(question: question, input: input, config: engine())
    }

    func editQuestion() {
        guard !run.busy else { return }
        back()
        searching = false
        query = ""
    }

    func setText(_ value: String) {
        guard input.text != value else { return }
        let reference = input.reference
        input = ActionInput(text: value)
        input.reference = reference
        notice = nil
    }

    func applySpokenIntent(_ text: String, warning: String?) {
        guard !run.busy, !asking else { return }
        if !text.isEmpty {
            if chosen == nil {
                query = ""
                searching = false
                question = ChatPanelController.appendingDictation(text, to: question)
            } else if !hasContext {
                setText(text)
            } else {
                intent = ChatPanelController.appendingDictation(text, to: intent)
            }
        }
        notice = warning ?? "已转写，请核对后再发送。"
        focusToken = UUID()
    }

    func removeText() {
        setText("")
        editingText = false
        focusToken = UUID()
    }

    @Published private(set) var isTemporary = false
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            highlight = temporary?.isLocal == true ? choices.count : 0
        }
    }
    @Published var highlight = 0
    @Published var notice: String?
    @Published var copied = false
    @Published var focusToken = UUID()
    var searchFocused = false
    var questionFocused = false
    private var feedback: Task<Void, Never>?
    private let engine: () -> EngineConfig?
    private let suggestions: [KoKAction]
    convenience init() {
        self.init(store: .shared, run: ActionRun(), suggestions: GuidedAction.featured.map(\.template), engine: { EngineManager.shared.selectedChatEngine })
    }
    init(store: ActionStore, run: ActionRun, suggestions: [KoKAction] = [], engine: @escaping () -> EngineConfig?) {
        self.suggestions = suggestions
        self.store = store; self.run = run; self.engine = engine
    }
    var temporary: KoKAction? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 4000 else { return nil }
        if let steps = ActionTextStep.suggest(trimmed) {
            guard input.reference == nil else { return nil }
            return .local(steps, name: "临时动作")
        }
        return KoKAction(name: "临时要求", instruction: trimmed)
    }
    var choices: [KoKAction] {
        let matches = store.matching(query).filter {
            input.reference == nil || !$0.isLocal || $0.tool?.needsImage == true
        }
        let featured = suggestions.filter { suggestion in
            PersonalSearch.matches(query: query, fields: [suggestion.name]) &&
            !store.actions.contains { $0.guidance == suggestion.guidance || $0.name == suggestion.name }
        }
        if input.reference != nil && ActionTextStep.suggest(query) != nil { return [] }
        // 输入明确的本机指令时，不能被同名 AI 动作抢走回车，也不因鼠标停留而外发。
        return temporary?.isLocal == true ? matches.filter(\.isLocal) : matches + featured
    }
    func isSuggestion(_ action: KoKAction) -> Bool { suggestions.contains { $0.id == action.id } }

    func revise() {
        guard !run.busy, !speech.active else { return }
        run.reset()
        notice = nil
        copied = false
        focusToken = UUID()
    }

    var selectionCount: Int { choices.count + (temporary == nil ? 0 : 1) }
    func move(_ delta: Int) {
        let count = selectionCount
        highlight = count == 0 ? 0 : (highlight + delta + count) % count
    }
    func chooseHighlighted() {
        let list = choices
        if list.indices.contains(highlight) { select(list[highlight], adHoc: isSuggestion(list[highlight])) }
        else if highlight == list.count, let temporary { select(temporary, adHoc: true) }
    }
    func prepare(input: ActionInput, action: KoKAction?, hint: String?) {
        clear()
        self.input = input; chosen = action; notice = hint
    }
    func clear() {
        speech.cancel()
        feedback?.cancel(); run.reset(); copied = false
        question = ""; asking = false; searching = false; editingText = false
        input = ActionInput(); chosen = nil; intent = ""; isTemporary = false; query = ""; highlight = 0; notice = nil; focusToken = UUID()
    }
    func back() {
        speech.cancel()
        asking = false
        run.reset(); chosen = nil; intent = ""; isTemporary = false; notice = nil; copied = false; highlight = 0; focusToken = UUID()
    }
    func continueWithResult() {
        guard run.complete, run.imageOutput == nil else { return }
        let next = run.output
        prepare(input: ActionInput(text: next), action: nil, hint: "上一步的结果 · 可以提问或选择动作")
    }
    /// 只允许面板内的 AI 快捷键进入预览或继续口述，不能打断现有动作。
    func stageShortcut(id: UUID?) -> Bool {
        guard run.phase == .idle, !asking, !speech.active, chosen?.isLocal != true else { return false }
        guard let id else { return true }
        guard let action = store.actions.first(where: { $0.id == id && $0.isEnabled }),
              !action.isLocal, action.guidance != .screenshot else { return false }
        if let chosen { return chosen == action }
        preview(action, adHoc: false)
        return true
    }

    func select(_ action: KoKAction, adHoc: Bool = false) {
        guard !run.busy, !speech.active else { return }
        let hasDraft = !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !action.isLocal && (input.reference != nil || action.guidance != nil || hasDraft) {
            preview(action, adHoc: adHoc)
        } else {
            execute(action, adHoc: adHoc)
        }
    }

    private func preview(_ action: KoKAction, adHoc: Bool) {
        chosen = action
        isTemporary = adHoc
        notice = nil
        copied = false
        if !hasContext && !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            setText(question)
            question = ""
            intent = ""
        } else {
            intent = question
        }
        focusToken = UUID()
    }

    func execute(_ action: KoKAction, adHoc: Bool = false, image: ActionImage.Source? = nil) {
        guard !run.busy, !speech.active else { return }
        guard adHoc || (action.isEnabled && store.actions.contains(action)) else {
            back(); notice = "动作已变更，请重新选择"; return
        }
        chosen = action; isTemporary = adHoc; copied = false; notice = nil
        if action.tool?.needsImage == true {
            if image != nil { input.reference = nil }
            let source = image ?? input.reference.map { .clipboard($0.data) } ?? ActionImage.clipboardSource()
            if run.run(action: action, text: "", config: nil, image: source), !adHoc { store.recordUse(id: action.id) }
            return
        }
        if (input.reference == nil || action.isLocal) && input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notice = action.tool == nil ? "先输入需要处理的文字" : "请粘贴要处理的网址"; focusToken = UUID(); return
        }
        if run.run(action: action, text: input.text, config: action.isLocal ? nil : engine(),
                   reference: input.reference, intent: intent), !adHoc { store.recordUse(id: action.id) }
    }
    func copyResult() {
        guard run.complete else { return }
        guard run.copyOutput() else { notice = "复制失败，请重试"; return }
        copied = true
        KOKAccessibility.announce("已复制结果")
        feedback?.cancel()
        feedback = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
            self?.copied = false
        }
    }
}
