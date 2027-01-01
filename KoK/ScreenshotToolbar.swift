//
//  ScreenshotToolbar.swift
//  KoK
//
//  截图浮层的标注工具栏：SwiftUI 负责按钮与布局，AppKit 负责把它
//  放在选区旁边并适配可用屏幕宽度。
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class ScreenshotToolbarModel: ObservableObject {
    @Published var selectedTool: ScreenshotTool = .rectangle
    @Published var selectedInk: ScreenshotInk = .red
    @Published var selectedLineWidth: CGFloat = ScreenshotTool.defaultLineWidth
    @Published var canUndo = false
    @Published var canRedo = false

    var onSelectTool: ((ScreenshotTool) -> Void)?
    var onSelectInk: ((ScreenshotInk) -> Void)?
    var onSelectLineWidth: ((CGFloat) -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?
    var onConfirm: (() -> Void)?
    var forReference = false
    var onReference: (() -> Void)?
    var onUseAsContext: (() -> Void)?
    var onTranslatePage: (() -> Void)?
    var onLongScreenshot: (() -> Void)?

    func selectTool(_ tool: ScreenshotTool) {
        selectedTool = tool
        onSelectTool?(tool)
    }

    func selectInk(_ ink: ScreenshotInk) {
        selectedInk = ink
        onSelectInk?(ink)
    }

    func selectLineWidth(_ width: CGFloat) {
        selectedLineWidth = width
        onSelectLineWidth?(width)
    }

    func undo() { onUndo?() }
    func redo() { onRedo?() }
    func save() { onSave?() }
    func cancel() { onCancel?() }
    func confirm() { onConfirm?() }
    func useAsContext() { onUseAsContext?() }
    func translatePage() { onTranslatePage?() }
    func longScreenshot() { onLongScreenshot?() }
}

struct ScreenshotToolbarView: View {
    @ObservedObject var model: ScreenshotToolbarModel
    var maxWidth: CGFloat = .infinity

    // 工具条与面板使用同一套动态文字和背景色。
    // 录音红只留给语音波形，所以「取消」用中性色，「确认」用语义绿。
    private let inkColor = KOKColor.chromeText
    private let accent = KOKColor.chromeText
    private let green = KOKColor.success

    var body: some View {
        // 竖屏和低分辨率副屏也保留全部工具与完成按钮。
        Group {
            if maxWidth >= (model.forReference ? 760 : 988) {
                HStack(spacing: 3) {
                    drawing
                    separator
                    palette
                    separator
                    history
                    separator
                    actions
                }
            } else if maxWidth >= 560 {
                VStack(spacing: 6) {
                    HStack(spacing: 3) { drawing; separator; palette; separator; history }
                    actions
                }
            } else {
                VStack(spacing: 6) {
                    HStack(spacing: 3) { drawing; separator; history }
                    palette
                    actions
                }
            }
        }
        .fixedSize()
    }

    private var drawing: some View {
        HStack(spacing: 3) {
            ForEach(ScreenshotTool.allCases) { tool in toolButton(tool) }
        }
    }

    private var palette: some View {
        HStack(spacing: 3) {
            ForEach(ScreenshotInk.palette, id: \.self) { ink in inkButton(ink) }
            separator
            ForEach(ScreenshotTool.lineWidths, id: \.self) { width in widthButton(width) }
        }
    }

    private var history: some View {
        HStack(spacing: 3) {
            iconButton("arrow.uturn.backward", title: "撤销（⌘Z）", disabled: !model.canUndo) { model.undo() }
            iconButton("arrow.uturn.forward", title: "重做（⇧⌘Z）", disabled: !model.canRedo) { model.redo() }
        }
    }

    private var actions: some View {
        HStack(spacing: 3) {
            if model.forReference {
                featureButton("photo", title: "用作参考图") { model.onReference?() }
            } else {
                featureButton("sparkles", title: "问 AI") { model.onReference?() }
                iconButton("plus.bubble", title: "带入对话") { model.useAsContext() }
                featureButton("character.bubble", title: "翻译整页") { model.translatePage() }
                featureButton("scroll", title: "长截图") { model.longScreenshot() }
                iconButton("square.and.arrow.down", title: "保存（⌘S）") { model.save() }
            }
            iconButton("xmark", title: "取消（Esc）") { model.cancel() }
            confirmButton
        }
    }

    private var separator: some View {
        RoundedRectangle(cornerRadius: 0.5)
            .fill(KOKColor.chromeHairline)
            .frame(width: 1, height: 20)
            .padding(.horizontal, 5)
    }

    private func toolButton(_ tool: ScreenshotTool) -> some View {
        Button {
            model.selectTool(tool)
        } label: {
            Image(systemName: tool.symbolName)
                .font(.system(size: 14, weight: .medium))
        }
        .buttonStyle(
            ScreenshotIconButtonStyle(
                tint: accent,
                selected: model.selectedTool == tool
            )
        )
        .help(tool.title)
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(model.selectedTool == tool ? .isSelected : [])
    }

    private func inkButton(_ ink: ScreenshotInk) -> some View {
        Button {
            model.selectInk(ink)
        } label: {
            Circle()
                .fill(ink.nsColor.swiftUIColor)
                .frame(width: 16, height: 16)
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.45), lineWidth: 0.8)
                )
        }
        .buttonStyle(
            ScreenshotColorButtonStyle(selected: model.selectedInk == ink)
        )
        .help("标注颜色：\(ink.accessibilityName)")
        .accessibilityLabel("标注颜色：\(ink.accessibilityName)")
        .accessibilityAddTraits(model.selectedInk == ink ? .isSelected : [])
    }

    private func widthButton(_ width: CGFloat) -> some View {
        Button {
            model.selectLineWidth(width)
        } label: {
            Circle()
                .fill(model.selectedInk.nsColor.swiftUIColor)
                .frame(width: width + 2, height: width + 2)
        }
        .buttonStyle(
            ScreenshotWidthButtonStyle(selected: model.selectedLineWidth == width)
        )
        .help("线条粗细 \(Int(width))")
        .accessibilityLabel("线条粗细 \(Int(width))")
        .accessibilityAddTraits(model.selectedLineWidth == width ? .isSelected : [])
    }

    private func iconButton(
        _ symbol: String,
        title: String,
        tint: Color? = nil,
        selected: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
        }
        .buttonStyle(
            ScreenshotIconButtonStyle(
                tint: tint ?? inkColor,
                selected: selected
            )
        )
        .disabled(disabled)
        .opacity(disabled ? 0.42 : 1)
        .help(title)
        .accessibilityLabel(title)
    }

    private var confirmButton: some View {
        Button {
            model.confirm()
        } label: {
            Image(systemName: "checkmark")
                .font(.system(size: 15, weight: .semibold))
        }
        .buttonStyle(
            ScreenshotIconButtonStyle(
                tint: green,
                selected: true
            )
        )
        .help(model.forReference ? "用作参考图（回车）" : "复制到剪贴板（回车或 ⌘C）")
        .accessibilityLabel(model.forReference ? "用作参考图" : "复制到剪贴板")
    }

    private func featureButton(
        _ symbol: String,
        title: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
            }
        }
        .buttonStyle(ScreenshotFeatureButtonStyle(tint: inkColor))
        .help(title)
        .accessibilityLabel(title)
    }
}

private struct ScreenshotIconButtonStyle: ButtonStyle {
    let tint: Color
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, tint: tint, selected: selected)
    }

    private struct StyledButton: View {
        let configuration: Configuration
        let tint: Color
        let selected: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(selected ? tint : KOKColor.chromeTextSecondary)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            selected
                                ? KOKColor.chromeFillStrong
                                : (configuration.isPressed
                                    ? KOKColor.chromeFillStrong
                                    : (hovering ? KOKColor.chromeFill : Color.clear))
                        )
                )
                .onHover { if hovering != $0 { hovering = $0 } }
                .kokAnimation(KOKMotion.feedback, value: hovering)
                .kokAnimation(KOKMotion.feedback, value: configuration.isPressed)
                .kokAnimation(KOKMotion.state, value: selected)
        }
    }
}

private struct ScreenshotColorButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, selected: selected)
    }

    private struct StyledButton: View {
        let configuration: Configuration
        let selected: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(
                            configuration.isPressed
                                ? KOKColor.chromeFillStrong
                                : (hovering ? KOKColor.chromeFill : Color.clear)
                        )
                )
                .overlay(
                    Circle()
                        .stroke(
                            selected ? KOKColor.ink : Color.clear,
                            lineWidth: 1.5
                        )
                )
                .onHover { if hovering != $0 { hovering = $0 } }
                .kokAnimation(KOKMotion.feedback, value: hovering)
                .kokAnimation(KOKMotion.feedback, value: configuration.isPressed)
                .kokAnimation(KOKMotion.state, value: selected)
        }
    }
}

private struct ScreenshotWidthButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, selected: selected)
    }

    private struct StyledButton: View {
        let configuration: Configuration
        let selected: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            selected
                                ? KOKColor.chromeFillStrong
                                : (configuration.isPressed
                                    ? KOKColor.chromeFillStrong
                                    : (hovering ? KOKColor.chromeFill : Color.clear))
                        )
                )
                .onHover { if hovering != $0 { hovering = $0 } }
                .kokAnimation(KOKMotion.feedback, value: hovering)
                .kokAnimation(KOKMotion.feedback, value: configuration.isPressed)
                .kokAnimation(KOKMotion.state, value: selected)
        }
    }
}

private struct ScreenshotFeatureButtonStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, tint: tint)
    }

    private struct StyledButton: View {
        let configuration: Configuration
        let tint: Color
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(tint)
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            configuration.isPressed
                                ? tint.opacity(0.10)
                                : (hovering ? tint.opacity(0.06) : Color.clear)
                        )
                )
                .onHover { if hovering != $0 { hovering = $0 } }
                .kokAnimation(KOKMotion.feedback, value: hovering)
                .kokAnimation(KOKMotion.feedback, value: configuration.isPressed)
        }
    }
}

private extension NSColor {
    var swiftUIColor: Color { Color(nsColor: self) }
}

// MARK: - AppKit 承载

/// 工具栏在悬浮选区里的 AppKit 容器：不透明底避免截图干扰文字对比度。
@MainActor
final class ScreenshotToolbarHostView: NSView {
    static let horizontalPadding: CGFloat = 10
    static let verticalPadding: CGFloat = 7

    private let hostingView: NSHostingView<AnyView>

    init(model: ScreenshotToolbarModel, maxWidth: CGFloat = .infinity) {
        let hostingView = NSHostingView(
            rootView: AnyView(ScreenshotToolbarView(model: model, maxWidth: maxWidth - Self.horizontalPadding * 2))
        )
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.translatesAutoresizingMaskIntoConstraints = true

        self.hostingView = hostingView
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 12
        refreshColors()
        layer?.borderWidth = 1
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.24
        layer?.shadowRadius = 16
        layer?.shadowOffset = CGSize(width: 0, height: -5)

        addSubview(hostingView)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor(KOKColor.readingPaper).cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    /// 工具栏内容尺寸不定，先让 SwiftUI 自行布局，再按内容 + padding 设置 frame。
    func sizeToFitContent() -> NSSize {
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        let contentWidth = max(1, fitting.width)
        let contentHeight = max(1, fitting.height)
        let size = NSSize(
            width: contentWidth + Self.horizontalPadding * 2,
            height: contentHeight + Self.verticalPadding * 2
        )
        frame.size = size
        return size
    }

    override func layout() {
        super.layout()
        hostingView.frame = NSRect(
            x: Self.horizontalPadding,
            y: Self.verticalPadding,
            width: max(1, bounds.width - Self.horizontalPadding * 2),
            height: max(1, bounds.height - Self.verticalPadding * 2)
        )
    }

    /// 让上层（选区视图）拿到一个可用的固定尺寸。
    var toolbarSize: NSSize {
        let size = sizeToFitContent()
        return size
    }
}
