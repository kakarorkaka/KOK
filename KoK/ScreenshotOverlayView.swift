//
//  ScreenshotOverlayView.swift
//  KoK
//
//  自绘截图浮层里的单屏内容：冻结画面、遮罩、选区、标注、文字输入框。
//  每个屏幕一个 view，由 ScreenshotOverlaySession 统一管理生命周期。
//

import AppKit

@MainActor
protocol ScreenshotOverlayViewDelegate: AnyObject {
    func overlayViewDidBeginSelection(_ view: ScreenshotOverlayView)
    func overlayViewDidFinishSelection(_ view: ScreenshotOverlayView)
    func overlayViewDidRequestCopy(_ view: ScreenshotOverlayView)
    func overlayViewDidRequestSave(_ view: ScreenshotOverlayView)
    func overlayViewDidRequestContext(_ view: ScreenshotOverlayView, reference: Bool)
    func overlayViewDidRequestTranslate(_ view: ScreenshotOverlayView)
    func overlayViewDidRequestLongScreenshot(_ view: ScreenshotOverlayView)
    func overlayViewDidRequestCancel(_ view: ScreenshotOverlayView)
}

@MainActor
final class ScreenshotOverlayView: NSView, NSTextFieldDelegate {
    weak var delegate: ScreenshotOverlayViewDelegate?

    var mode: ScreenshotMode = .editor
    let screenIndex: Int
    private let screenCapture: ScreenshotScreen

    private var selection: CGRect?
    private var selectionStart: CGPoint?
    private var annotationStart: CGPoint?
    private var draft: ScreenshotAnnotation?
    private var history = ScreenshotAnnotationHistory()

    private var activeTool: ScreenshotTool = .rectangle
    private var activeInk: ScreenshotInk = .red
    private var activeLineWidth: CGFloat = ScreenshotTool.defaultLineWidth

    private var toolbarModel: ScreenshotToolbarModel?
    private var toolbarHost: ScreenshotToolbarHostView?

    private var activeTextField: NSTextField?
    private var pendingTextOrigin: CGPoint?
    private var pendingTextInk: ScreenshotInk?
    private var pendingTextFontSize: CGFloat?
    private var isCommittingText = false

    private let minimumSelectionSide: CGFloat = 8

    init(screen: ScreenshotScreen, screenIndex: Int) {
        self.screenCapture = screen
        self.screenIndex = screenIndex
        super.init(frame: NSRect(origin: .zero, size: screen.pointSize))
        autoresizingMask = [.width, .height]
        wantsLayer = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func keyDown(with event: NSEvent) {
        if handleKeyDown(event) { return }
        super.keyDown(with: event)
    }

    var selectionScreenRect: CGRect? {
        guard let selection, let window else { return nil }
        return window.convertToScreen(convert(selection, to: nil))
    }

    var canUseSelection: Bool {
        selection != nil && selectionStart == nil && draft == nil && annotationStart == nil
    }

    // MARK: - 供会话调用

    /// 把当前选区、标注和（如果正在输入的）文字合成为最终 PNG。
    func makeFinalOutput() -> ScreenshotRenderedImage? {
        commitActiveText()
        return makeOutput(annotations: history.annotations)
    }

    func makeQuestionCapture() -> SelectionProvider.Capture? {
        guard canUseSelection, let selection else { return nil }
        commitActiveText()
        return ScreenshotAnnotationRenderer.renderQuestion(screen: screenCapture, selection: selection,
                                                           annotations: history.annotations, screenRect: selectionScreenRect)
    }

    /// 给「翻译整页」用的底图：忽略标注，避免画笔/马赛克挡住 OCR 文字。
    func makeBaseOutput() -> ScreenshotRenderedImage? {
        commitActiveText()
        return makeOutput(annotations: [])
    }

    func makeLongScreenshotSelection() -> ScreenshotLongSelection? {
        guard let selection else { return nil }
        return ScreenshotLongSelection(
            screen: screenCapture.screen,
            rect: selection,
            scale: screenCapture.scale
        )
    }

    private func makeOutput(annotations: [ScreenshotAnnotation]) -> ScreenshotRenderedImage? {
        guard let selection else { return nil }
        return ScreenshotAnnotationRenderer.renderFinal(
            screenCGImage: screenCapture.cgImage,
            pixelatedImage: screenCapture.pixelatedImage,
            screenPointSize: screenCapture.pointSize,
            screenScale: screenCapture.scale,
            selection: selection,
            annotations: annotations
        )
    }

    /// 会话在收尾时调用，丢掉还没提交的输入框。
    func discardTextEditing() {
        cancelActiveText()
    }

    /// 键盘事件统一从会话的本地监听器转过来。
    /// 返回 true 表示已经消费，不再交给 AppKit。
    func handleKeyDown(_ event: NSEvent) -> Bool {
        if activeTextField != nil {
            if event.keyCode == 53 { // Escape: 先取消正在输入的文字
                cancelActiveText()
                return true
            }
            if event.keyCode == 36 || event.keyCode == 76 { // Return: 提交文字
                commitActiveText()
                return true
            }
            return false
        }

        if event.keyCode == 53 { // Escape
            delegate?.overlayViewDidRequestCancel(self)
            return true
        }

        // 拖选过程中不允许 ⌘C、回车、⌘S 提前提交局部图片或改写剪贴板。
        if mode == .questionArea { return true }
        guard selection != nil else { return false }

        if event.keyCode == 36 || event.keyCode == 76 { // Return / 小键盘 Enter
            requestConfirm()
            return true
        }

        guard event.modifierFlags.contains(.command),
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return false
        }

        switch key {
        case "z":
            if event.modifierFlags.contains(.shift) {
                requestRedo()
            } else {
                requestUndo()
            }
            return true
        case "s":
            requestSave()
            return true
        case "c":
            requestConfirm()
            return true
        default:
            return false
        }
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current else { return }

        screenCapture.image.draw(in: bounds)
        drawDimming()

        if let selection {
            var visible = history.annotations
            if let draft {
                visible.append(draft)
            }
            ScreenshotAnnotationRenderer.draw(
                annotations: visible,
                screenPointSize: screenCapture.pointSize,
                pixelatedImage: screenCapture.pixelatedImage,
                clipRect: selection
            )
            drawSelectionBorder(selection)
            drawSelectionSizeLabel(selection)
        } else {
            drawSelectionHint()
        }

        context.flushGraphics()
    }

    private func drawDimming() {
        let dim = NSBezierPath(rect: bounds)
        if let selection {
            dim.appendRect(selection)
            dim.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.36).setFill()
        dim.fill()
    }

    private func drawSelectionBorder(_ rect: CGRect) {
        let outer = NSBezierPath(rect: rect)
        outer.lineWidth = 4
        NSColor.white.withAlphaComponent(0.82).setStroke()
        outer.stroke()

        let inner = NSBezierPath(rect: rect)
        inner.lineWidth = 2
        screenshotGreen.setStroke()
        inner.stroke()
    }

    private func drawSelectionHint() {
        let text = mode == .questionArea ? "拖动框选，松开带回提问框 · Esc 取消" : "拖动选择截图区域 · Esc 取消"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let textSize = attributed.size()
        let padding = NSSize(width: 12, height: 7)
        let pillSize = NSSize(
            width: ceil(textSize.width) + padding.width * 2,
            height: ceil(textSize.height) + padding.height * 2
        )
        let rect = NSRect(
            x: (bounds.width - pillSize.width) / 2,
            y: bounds.height - pillSize.height - 32,
            width: pillSize.width,
            height: pillSize.height
        )
        drawPill(rect: rect, attributed: attributed, textSize: textSize, padding: padding)
    }

    private func drawSelectionSizeLabel(_ rect: CGRect) {
        guard rect.width > 0, rect.height > 0 else { return }

        let width = max(1, Int((rect.width * screenCapture.scale).rounded()))
        let height = max(1, Int((rect.height * screenCapture.scale).rounded()))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        var sizeLabel = "\(width) × \(height)"
        if canUseSelection, mode == .editor {
            if VoiceShortcutManager.shared.smartFn { sizeLabel += "   ·   按住 Fn 问 AI" }
            if let key = HotKeyManager.shared.questionKeyLabel { sizeLabel += "   ·   \(key) 提问" }
        }
        let attributed = NSAttributedString(string: sizeLabel, attributes: attributes)
        let textSize = attributed.size()
        let padding = NSSize(width: 8, height: 4)
        let pillSize = NSSize(
            width: ceil(textSize.width) + padding.width * 2,
            height: ceil(textSize.height) + padding.height * 2
        )

        guard let labelRect = Self.sizeLabelFrame(selection: rect, size: pillSize,
                                                  bounds: bounds, toolbar: toolbarHost?.frame) else { return }
        drawPill(
            rect: labelRect,
            attributed: attributed,
            textSize: textSize,
            padding: padding
        )
    }

    /// 在屏幕内寻找不遮挡工具条的位置。优先放在选区外，最后才覆盖选区边缘。
    static func sizeLabelFrame(selection: CGRect, size: CGSize, bounds: CGRect, toolbar: CGRect?) -> CGRect? {
        let safe = bounds.insetBy(dx: 4, dy: 4)
        guard size.width <= safe.width, size.height <= safe.height else { return nil }
        let avoid = toolbar?.insetBy(dx: -4, dy: -4)
        let x = min(max(selection.minX, safe.minX), safe.maxX - size.width)
        var positions = [selection.maxY + 6, selection.minY - size.height - 6,
                         selection.maxY - size.height - 6, selection.minY + 6]
        if let avoid {
            positions.append(contentsOf: [avoid.maxY, avoid.minY - size.height])
        }
        for y in positions {
            let candidate = CGRect(origin: CGPoint(x: x, y: y), size: size)
            if safe.contains(candidate), avoid?.intersects(candidate) != true { return candidate }
        }
        return nil
    }

    private func drawPill(
        rect: NSRect,
        attributed: NSAttributedString,
        textSize: NSSize,
        padding: NSSize
    ) {
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
        attributed.draw(
            at: NSPoint(
                x: rect.minX + padding.width,
                y: rect.minY + (rect.height - textSize.height) / 2
            )
        )
    }

    private var screenshotGreen: NSColor {
        NSColor(srgbRed: 0.13, green: 0.78, blue: 0.40, alpha: 1)
    }

    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)

        if activeTextField != nil {
            commitActiveText()
            return
        }

        if selection == nil {
            let clamped = clampedToBounds(point)
            selectionStart = clamped
            selection = CGRect(origin: clamped, size: .zero)
            delegate?.overlayViewDidBeginSelection(self)
            window?.makeFirstResponder(self)
            needsDisplay = true
            return
        }

        guard mode != .questionArea, let selection, selection.contains(point) else { return }
        beginAnnotation(at: point)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)

        if let start = selectionStart {
            let current = clampedToBounds(point)
            selection = rect(from: start, to: current)
            needsDisplay = true
            return
        }

        guard draft != nil, annotationStart != nil else { return }
        updateDraft(to: clampedToSelection(point))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let start = selectionStart {
            let end = clampedToBounds(convert(event.locationInWindow, from: nil))
            selection = rect(from: start, to: end)
            selectionStart = nil
            finishSelection()
            return
        }

        guard draft != nil else { return }
        let final = draft
        draft = nil
        annotationStart = nil

        if let final, isMeaningful(final) {
            history.append(final)
            syncToolbarState()
        }
        needsDisplay = true
    }

    // MARK: - 选区

    private func finishSelection() {
        guard let selection,
              let snapped = snappedSelection(selection) else {
            self.selection = nil
            needsDisplay = true
            return
        }

        self.selection = snapped
        delegate?.overlayViewDidFinishSelection(self)
        guard mode != .questionArea else { return }
        presentToolbar()
        window?.makeFirstResponder(self)
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private func snappedSelection(_ rect: CGRect) -> CGRect? {
        let screenRect = CGRect(origin: .zero, size: screenCapture.pointSize)
        let clipped = rect.intersection(screenRect)
        guard clipped.width >= minimumSelectionSide, clipped.height >= minimumSelectionSide else {
            return nil
        }

        let snapped = CGRect(
            x: clipped.minX.rounded(.down),
            y: clipped.minY.rounded(.down),
            width: max(1, clipped.width.rounded(.up)),
            height: max(1, clipped.height.rounded(.up))
        ).intersection(screenRect)

        guard snapped.width >= minimumSelectionSide, snapped.height >= minimumSelectionSide else {
            return nil
        }
        return snapped
    }

    private func presentToolbar() {
        guard toolbarHost == nil else { return }

        let model = ScreenshotToolbarModel()
        model.forReference = mode == .reference
        model.onReference = { [weak self] in self?.requestContext(reference: true) }
        model.selectedTool = activeTool
        model.selectedInk = activeInk
        model.selectedLineWidth = activeLineWidth
        model.canUndo = history.canUndo
        model.canRedo = history.canRedo

        model.onSelectTool = { [weak self] tool in
            guard let self else { return }
            self.commitActiveText()
            self.activeTool = tool
            self.window?.invalidateCursorRects(for: self)
            self.window?.makeFirstResponder(self)
        }
        model.onSelectInk = { [weak self] ink in
            guard let self else { return }
            self.commitActiveText()
            self.activeInk = ink
            self.window?.makeFirstResponder(self)
        }
        model.onSelectLineWidth = { [weak self] width in
            guard let self else { return }
            self.commitActiveText()
            self.activeLineWidth = width
            self.window?.makeFirstResponder(self)
        }
        model.onUndo = { [weak self] in self?.requestUndo() }
        model.onRedo = { [weak self] in self?.requestRedo() }
        model.onSave = { [weak self] in self?.requestSave() }
        model.onCancel = { [weak self] in self?.requestCancel() }
        model.onConfirm = { [weak self] in self?.requestConfirm() }
        model.onUseAsContext = { [weak self] in self?.requestContext() }
        model.onTranslatePage = { [weak self] in self?.requestTranslate() }
        model.onLongScreenshot = { [weak self] in self?.requestLongScreenshot() }

        let host = ScreenshotToolbarHostView(model: model, maxWidth: bounds.width - 20)
        addSubview(host)
        toolbarModel = model
        toolbarHost = host
        layoutToolbar()
    }

    private func layoutToolbar() {
        guard let toolbarHost, let selection else { return }
        let size = toolbarHost.sizeToFitContent()
        let margin: CGFloat = 10
        let gap: CGFloat = 12

        var x = selection.midX - size.width / 2
        x = min(max(x, margin), max(margin, bounds.width - size.width - margin))

        var y = selection.minY - size.height - gap
        if y < margin {
            y = selection.maxY + gap
        }
        y = min(max(y, margin), max(margin, bounds.height - size.height - margin))
        toolbarHost.frame.origin = NSPoint(x: x.rounded(), y: y.rounded())
    }

    // MARK: - 标注

    private func beginAnnotation(at point: CGPoint) {
        let start = clampedToSelection(point)
        annotationStart = start

        switch activeTool {
        case .rectangle:
            draft = .rectangle(rect: .zero, ink: activeInk, lineWidth: activeLineWidth)
        case .ellipse:
            draft = .ellipse(rect: .zero, ink: activeInk, lineWidth: activeLineWidth)
        case .arrow:
            draft = .arrow(
                start: start,
                end: start,
                ink: activeInk,
                lineWidth: activeLineWidth
            )
        case .brush:
            draft = .brush(
                points: [start],
                ink: activeInk,
                lineWidth: activeLineWidth
            )
        case .mosaic:
            draft = .mosaic(rect: .zero)
        case .text:
            annotationStart = nil
            beginTextEditing(at: start)
        }
        needsDisplay = true
    }

    private func updateDraft(to end: CGPoint) {
        guard let start = annotationStart, let draft else { return }

        switch draft {
        case .rectangle(_, let ink, let lineWidth):
            self.draft = .rectangle(
                rect: rect(from: start, to: end),
                ink: ink,
                lineWidth: lineWidth
            )
        case .ellipse(_, let ink, let lineWidth):
            self.draft = .ellipse(
                rect: rect(from: start, to: end),
                ink: ink,
                lineWidth: lineWidth
            )
        case .arrow(_, _, let ink, let lineWidth):
            self.draft = .arrow(
                start: start,
                end: end,
                ink: ink,
                lineWidth: lineWidth
            )
        case .brush(let points, let ink, let lineWidth):
            var next = points
            if let last = next.last {
                let distance = hypot(end.x - last.x, end.y - last.y)
                if distance >= 1.0 {
                    next.append(end)
                }
            } else {
                next.append(end)
            }
            self.draft = .brush(points: next, ink: ink, lineWidth: lineWidth)
        case .mosaic:
            self.draft = .mosaic(rect: rect(from: start, to: end))
        case .text:
            break
        }
    }

    private func isMeaningful(_ annotation: ScreenshotAnnotation) -> Bool {
        switch annotation {
        case .rectangle(let rect, _, _), .ellipse(let rect, _, _), .mosaic(let rect):
            let rect = rect.standardized
            return rect.width >= 2 && rect.height >= 2
        case .arrow(let start, let end, _, _):
            return hypot(end.x - start.x, end.y - start.y) >= 3
        case .brush(let points, _, _):
            return points.count >= 2
        case .text:
            return true
        }
    }

    // MARK: - 文字输入

    private func beginTextEditing(at point: CGPoint) {
        guard let selection else { return }

        let fontSize = ScreenshotTool.textFontSize
        let fieldHeight = ceil(fontSize * 1.5) + 2
        let preferredWidth = min(280, max(120, selection.width - 8))
        let width = min(preferredWidth, max(80, selection.width - 8))
        let x = min(
            max(point.x, selection.minX + 2),
            max(selection.minX + 2, selection.maxX - width - 2)
        )
        let y = min(
            max(point.y, selection.minY + 2),
            max(selection.minY + 2, selection.maxY - fieldHeight - 2)
        )

        let field = NSTextField(frame: NSRect(x: x, y: y, width: width, height: fieldHeight))
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = true
        field.backgroundColor = editorBackground(for: activeInk)
        field.textColor = activeInk.nsColor
        field.font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        // 保留系统焦点环：这是遮罩里唯一的文字输入，去掉之后键盘用户看不出焦点落在哪。
        field.focusRingType = .default
        field.placeholderString = "输入文字"
        field.lineBreakMode = .byClipping
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        field.wantsLayer = true
        field.layer?.cornerRadius = 5
        field.layer?.masksToBounds = true
        field.setAccessibilityLabel("截图文字标注")

        addSubview(field)
        activeTextField = field
        pendingTextOrigin = CGPoint(x: x, y: y)
        pendingTextInk = activeInk
        pendingTextFontSize = fontSize

        window?.makeKey()
        window?.makeFirstResponder(field)
        window?.invalidateCursorRects(for: self)
    }

    private func editorBackground(for ink: ScreenshotInk) -> NSColor {
        let luminance = 0.2126 * ink.red + 0.7152 * ink.green + 0.0722 * ink.blue
        return luminance > 0.62
            ? NSColor.black.withAlphaComponent(0.74)
            : NSColor.white.withAlphaComponent(0.92)
    }

    private func commitActiveText() {
        guard !isCommittingText, let field = activeTextField else { return }
        isCommittingText = true
        defer { isCommittingText = false }

        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = pendingTextOrigin ?? field.frame.origin
        let ink = pendingTextInk ?? activeInk
        let fontSize = pendingTextFontSize ?? ScreenshotTool.textFontSize

        field.delegate = nil
        field.removeFromSuperview()
        activeTextField = nil
        pendingTextOrigin = nil
        pendingTextInk = nil
        pendingTextFontSize = nil

        if !text.isEmpty {
            history.append(.text(origin: origin, text: text, ink: ink, fontSize: fontSize))
            syncToolbarState()
        }

        window?.makeFirstResponder(self)
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private func cancelActiveText() {
        guard let field = activeTextField else { return }
        field.delegate = nil
        field.removeFromSuperview()
        activeTextField = nil
        pendingTextOrigin = nil
        pendingTextInk = nil
        pendingTextFontSize = nil
        window?.makeFirstResponder(self)
        window?.invalidateCursorRects(for: self)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === activeTextField else { return }
        commitActiveText()
    }

    func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitActiveText()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelActiveText()
            return true
        }
        return false
    }

    // MARK: - 工具栏动作

    private func requestUndo() {
        if activeTextField != nil {
            commitActiveText()
        }
        if history.undo() {
            syncToolbarState()
            needsDisplay = true
        }
        window?.makeFirstResponder(self)
    }

    private func requestRedo() {
        if activeTextField != nil {
            commitActiveText()
        }
        if history.redo() {
            syncToolbarState()
            needsDisplay = true
        }
        window?.makeFirstResponder(self)
    }

    private func requestSave() {
        guard mode == .editor else { return }
        commitActiveText()
        delegate?.overlayViewDidRequestSave(self)
    }

    private func requestConfirm() {
        if mode == .reference { requestContext(reference: true); return }
        commitActiveText()
        delegate?.overlayViewDidRequestCopy(self)
    }

    private func requestContext(reference: Bool = false) {
        commitActiveText()
        delegate?.overlayViewDidRequestContext(self, reference: reference)
    }

    private func requestTranslate() {
        commitActiveText()
        delegate?.overlayViewDidRequestTranslate(self)
    }

    private func requestLongScreenshot() {
        commitActiveText()
        delegate?.overlayViewDidRequestLongScreenshot(self)
    }

    private func requestCancel() {
        delegate?.overlayViewDidRequestCancel(self)
    }

    private func syncToolbarState() {
        toolbarModel?.canUndo = history.canUndo
        toolbarModel?.canRedo = history.canRedo
    }

    // MARK: - 坐标

    private func clampedToBounds(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, 0), bounds.width),
            y: min(max(point.y, 0), bounds.height)
        )
    }

    private func clampedToSelection(_ point: CGPoint) -> CGPoint {
        if let selection, selection.contains(point) {
            return point
        }
        guard let selection else { return clampedToBounds(point) }
        return CGPoint(
            x: min(max(point.x, selection.minX), selection.maxX),
            y: min(max(point.y, selection.minY), selection.maxY)
        )
    }

    private func rect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }

    // MARK: - 光标

    override func resetCursorRects() {
        let cursor: NSCursor
        if activeTextField != nil {
            cursor = .iBeam
        } else if selection == nil {
            cursor = .crosshair
        } else {
            cursor = activeTool == .text ? .iBeam : .crosshair
        }
        addCursorRect(bounds, cursor: cursor)
    }
}
