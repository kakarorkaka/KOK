import AppKit
import Combine
import SwiftUI

@MainActor
final class ActionPanelController: PanelController {
    static let shared = ActionPanelController()
    override var preferredWidth: CGFloat { 480 }
    override var preferredHeight: CGFloat { 456 }
    override var minimumSize: NSSize { NSSize(width: 390, height: 244) }
    override var persistenceKey: String { "actions" }
    var openSettings: ((KoKAction?) -> Void)?
    private let model = ActionWorkspace()
    var recordingSpeech: Bool { model.speech.active }
    private var capture: Task<Void, Never>?
    private var invocation = UUID()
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
            if self.model.chosen == nil && self.model.searchFocused && modifiers.isEmpty {
                switch event.keyCode {
                case 125: self.model.move(1); return true
                case 126: self.model.move(-1); return true
                case 36, 76: if !event.isARepeat { self.model.chooseHighlighted() }; return true
                default: break
                }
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
        return !writing && !model.speech.active && !VoiceTypingController.shared.isActive && !ScreenshotCapture.isActive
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
        present(input: ActionInput(text: text), action: nil, hint: "来自\(source) · 请选择动作")
    }

    func invoke(id: UUID?) {
        guard canPresent else { return }
        if isVisible, panel?.isKeyWindow == true && NSApp.isActive {
            // 重复快捷键不重复计费，也不把自己的结果误当作下一次选区。
            panel?.makeKeyAndOrderFront(nil)
            return
        }
        if isVisible { hideWindow() }
        guard capture == nil else { return }
        let action = ActionStore.shared.actions.first { $0.id == id && $0.isEnabled }
        guard id == nil || action != nil else { return }
        // 图片快捷键明确读取已复制的位图，不模拟 ⌘C，也不尝试获取文字选区。
        if let action, action.tool?.needsImage == true {
            present(input: ActionInput(), action: action, hint: nil, direct: true)
            return
        }
        let source = NSWorkspace.shared.frontmostApplication
        let expectedService = action?.isLocal == true ? nil : EngineManager.shared.selectedChatEngine
        let token = UUID()
        invocation = token
        capture = Task { [weak self] in
            guard let self else { return }
            defer { if self.invocation == token { self.capture = nil } }
            do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
            guard self.canPresent, let source, NSWorkspace.shared.frontmostApplication == source else { return }
            if source.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                self.present(input: ActionInput(), action: action, hint: action?.tool?.guide ?? "粘贴文字或网址，或选择图片动作处理已复制的图片。")
                return
            }
            let selection = await SelectionProvider.capture(textOnly: true)
            guard self.invocation == token, !Task.isCancelled, self.canPresent,
                  NSWorkspace.shared.frontmostApplication == source else { return }
            if let action, !ActionStore.shared.actions.contains(action) { return }
            var input = ActionInput(capture: selection)
            var hint: String?
            if selection.truncated { hint = "选区超过 20,000 字，未处理。请缩短后再试。" }
            else if selection.failure == .secure { hint = "安全输入期间无法读取选区。" }
            else if selection.failure == .permission { hint = "读取选区需要辅助功能权限，也可以手动粘贴。" }
            else if selection.sourceApp != source || selection.failure == .focusChanged {
                input = ActionInput(); hint = "来源已变化，未处理。请重新选择或粘贴。"
            } else if input.text.isEmpty { hint = action?.tool?.guide ?? "没有读到选中文字。可以粘贴文字或网址，或选择图片动作。" }
            let verified = action != nil && hint == nil && (action?.isLocal == true || expectedService == EngineManager.shared.selectedChatEngine)
                && WriteBackTarget.verifiesSelection(input.text, in: source)
            guard NSWorkspace.shared.frontmostApplication == source else { return }
            if action != nil && hint == nil && !verified { hint = "请先核对获取的文字，再运行。" }
            self.present(input: input, action: action, hint: hint, direct: verified)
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
        if let action, direct, hint == nil { model.execute(action) }
    }

    override func hideWindow() {
        guard !writing else { return }
        resizeTask?.cancel()
        invocation = UUID()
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
    private var feedback: Task<Void, Never>?
    private let engine: () -> EngineConfig?
    convenience init() {
        self.init(store: .shared, run: ActionRun(), engine: { EngineManager.shared.selectedChatEngine })
    }
    init(store: ActionStore, run: ActionRun, engine: @escaping () -> EngineConfig?) {
        self.store = store; self.run = run; self.engine = engine
    }
    var temporary: KoKAction? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 4000 else { return nil }
        if let steps = ActionTextStep.suggest(trimmed) {
            return .local(steps, name: "临时动作")
        }
        return KoKAction(name: "临时要求", instruction: trimmed)
    }
    var choices: [KoKAction] {
        let matches = store.matching(query)
        // 输入明确的本机指令时，不能被同名 AI 动作抢走回车，也不因鼠标停留而外发。
        return temporary?.isLocal == true ? matches.filter(\.isLocal) : matches
    }
    var selectionCount: Int { choices.count + (temporary == nil ? 0 : 1) }
    func move(_ delta: Int) {
        let count = selectionCount
        highlight = count == 0 ? 0 : (highlight + delta + count) % count
    }
    func chooseHighlighted() {
        let list = choices
        if list.indices.contains(highlight) { execute(list[highlight]) }
        else if highlight == list.count, let temporary { execute(temporary, adHoc: true) }
    }
    func prepare(input: ActionInput, action: KoKAction?, hint: String?) {
        clear()
        self.input = input; chosen = action; notice = hint
    }
    func clear() {
        speech.cancel()
        feedback?.cancel(); run.reset(); copied = false
        input = ActionInput(); chosen = nil; isTemporary = false; query = ""; highlight = 0; notice = nil; focusToken = UUID()
    }
    func back() {
        speech.cancel()
        run.reset(); chosen = nil; isTemporary = false; notice = nil; copied = false; highlight = 0; focusToken = UUID()
    }
    func continueWithResult() {
        guard run.complete, run.imageOutput == nil else { return }
        let next = run.output
        prepare(input: ActionInput(text: next), action: nil, hint: "上一步的结果 · 选择下一个动作")
    }
    func execute(_ action: KoKAction, adHoc: Bool = false, image: ActionImage.Source? = nil) {
        guard !run.busy, !speech.active else { return }
        guard adHoc || (action.isEnabled && store.actions.contains(action)) else {
            back(); notice = "动作已变更，请重新选择"; return
        }
        chosen = action; isTemporary = adHoc; copied = false; notice = nil
        if action.tool?.needsImage == true {
            let source = image ?? ActionImage.clipboardSource()
            if run.run(action: action, text: "", config: nil, image: source), !adHoc { store.recordUse(id: action.id) }
            return
        }
        if input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notice = action.tool == nil ? "先输入需要处理的文字" : "请粘贴要处理的网址"; focusToken = UUID(); return
        }
        if run.run(action: action, text: input.text, config: action.isLocal ? nil : engine()), !adHoc { store.recordUse(id: action.id) }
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
