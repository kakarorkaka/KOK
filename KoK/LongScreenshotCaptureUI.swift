//
//  LongScreenshotCaptureUI.swift
//  KoK
//
//  长截图抓取时的可视反馈：仍然保留选区框，右侧显示已经拼接出来的长图，
//  右下角给出保存 / 取消 / 完成操作。
//

import AppKit
import Combine
import CoreGraphics
import SwiftUI

@MainActor
final class LongScreenshotCaptureModel: ObservableObject {
    @Published var frameCount = 0
    @Published var acceptedShiftCount = 0
    @Published var previewImage: NSImage?
    @Published var pixelWidth = 0
    @Published var pixelHeight = 0
    @Published var warning: String?
    @Published var isFinishing = false

    var canFinish: Bool {
        frameCount > 0 && !isFinishing
    }

    var statusText: String {
        if isFinishing {
            return "正在生成长图…"
        }
        if let warning, !warning.isEmpty {
            return warning
        }
        guard frameCount > 0, pixelWidth > 0, pixelHeight > 0 else {
            return "等待第一帧画面…"
        }
        if acceptedShiftCount == 0 {
            return "尚未检测到滚动 · \(pixelWidth) × \(pixelHeight) px"
        }
        return "已拼接 \(acceptedShiftCount) 段 · \(pixelWidth) × \(pixelHeight) px"
    }

    var statusIsWarning: Bool {
        !isFinishing && warning != nil
    }

    func markEnding() {
        isFinishing = true
    }
}

// MARK: - 实时预览

private struct LongScreenshotLivePreviewView: View {
    @ObservedObject var model: LongScreenshotCaptureModel

    var body: some View {
        ZStack {
            Color(nsColor: NSColor(srgbRed: 0x1B / 255, green: 0x1D / 255, blue: 0x21 / 255, alpha: 1))

            if let preview = model.previewImage {
                Image(nsImage: preview)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                VStack(spacing: 9) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.white.opacity(0.8))
                    Text("正在抓取画面…")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.7))
                }
            }
        }
        .frame(width: 380, height: 300)
        .overlay(alignment: .topLeading) {
            statusBadge
                .padding(10)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
        .environment(\.colorScheme, .dark)
    }

    private var statusBadge: some View {
        Text(model.statusText)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(
                model.statusIsWarning
                    ? KOKColor.warning
                    : KOKColor.chromeText
            )
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.55), in: Capsule())
    }
}

@MainActor
final class LongScreenshotLivePreviewController {
    private let model: LongScreenshotCaptureModel
    private var panel: NSPanel?

    init(model: LongScreenshotCaptureModel) {
        self.model = model
    }

    func show(for selection: ScreenshotLongSelection) {
        let panel = LongScreenshotDisplayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 300),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(
            rawValue: NSWindow.Level.screenSaver.rawValue + 1
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.tabbingMode = .disallowed
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
        panel.contentView = NSHostingView(
            rootView: LongScreenshotLivePreviewView(model: model)
        )
        panel.setFrameOrigin(
            LongScreenshotOverlayLayout.previewOrigin(
                size: panel.frame.size,
                selection: selection
            )
        )
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func hide() {
        panel?.close()
        panel = nil
    }
}

// MARK: - 选区外框

private final class LongScreenshotSelectionOverlayView: NSView {
    private let selection: CGRect
    private let scale: CGFloat

    init(selection: CGRect, scale: CGFloat) {
        self.selection = selection
        self.scale = scale
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        wantsLayer = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let dim = NSBezierPath(rect: bounds)
        dim.appendRect(selection)
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.36).setFill()
        dim.fill()

        drawSelectionBorder()
        drawSelectionSizeLabel()
        drawInstruction()
    }

    private func drawSelectionBorder() {
        let outer = NSBezierPath(rect: selection)
        outer.lineWidth = 4
        NSColor.white.withAlphaComponent(0.82).setStroke()
        outer.stroke()

        let inner = NSBezierPath(rect: selection)
        inner.lineWidth = 2
        NSColor(srgbRed: 0x30 / 255, green: 0xD1 / 255, blue: 0x58 / 255, alpha: 1).setStroke()
        inner.stroke()
    }

    private func drawSelectionSizeLabel() {
        guard selection.width > 0, selection.height > 0 else { return }
        let width = max(1, Int((selection.width * scale).rounded()))
        let height = max(1, Int((selection.height * scale).rounded()))
        let attributed = NSAttributedString(
            string: "\(width) × \(height)",
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
        )
        let pillSize = pillSize(for: attributed, padding: NSSize(width: 8, height: 4))
        var origin = NSPoint(x: selection.minX, y: selection.maxY + 6)
        if origin.y + pillSize.height > bounds.height - 4 {
            origin.y = selection.maxY - pillSize.height - 6
        }
        origin.x = min(max(origin.x, 4), bounds.width - pillSize.width - 4)
        origin.y = min(max(origin.y, 4), bounds.height - pillSize.height - 4)
        drawPill(
            rect: NSRect(origin: origin, size: pillSize),
            attributed: attributed,
            padding: NSSize(width: 8, height: 4)
        )
    }

    private func drawInstruction() {
        let attributed = NSAttributedString(
            string: "长截图 · 慢慢向下滚动页面 · ↵ 完成 · Esc 取消",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
                .foregroundColor: NSColor.white,
            ]
        )
        let padding = NSSize(width: 12, height: 7)
        let pillSize = pillSize(for: attributed, padding: padding)
        let origin = NSPoint(
            x: (bounds.width - pillSize.width) / 2,
            y: bounds.height - pillSize.height - 32
        )
        drawPill(
            rect: NSRect(origin: origin, size: pillSize),
            attributed: attributed,
            padding: padding
        )
    }

    private func pillSize(for attributed: NSAttributedString, padding: NSSize) -> NSSize {
        let textSize = attributed.size()
        return NSSize(
            width: ceil(textSize.width) + padding.width * 2,
            height: ceil(textSize.height) + padding.height * 2
        )
    }

    private func drawPill(
        rect: NSRect,
        attributed: NSAttributedString,
        padding: NSSize
    ) {
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
        let textSize = attributed.size()
        attributed.draw(
            at: NSPoint(
                x: rect.minX + padding.width,
                y: rect.minY + (rect.height - textSize.height) / 2
            )
        )
    }
}

@MainActor
final class LongScreenshotSelectionOverlayController {
    private var window: NSWindow?

    func show(for selection: ScreenshotLongSelection) {
        let screen = selection.screen
        let window = LongScreenshotOverlayWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.isMovable = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
        window.contentView = LongScreenshotSelectionOverlayView(
            selection: selection.rect,
            scale: selection.scale
        )
        window.orderFrontRegardless()
        self.window = window
    }

    func hide() {
        window?.close()
        window = nil
    }
}

// MARK: - 右下角操作条

private struct LongScreenshotActionButtonStyle: ButtonStyle {
    let tint: Color
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 38, height: 38)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(configuration.isPressed ? 0.08 : 0))
            )
            .opacity(isEnabled ? 1 : 0.32)
    }
}

private struct LongScreenshotActionBarView: View {
    @ObservedObject var model: LongScreenshotCaptureModel
    let onSave: () -> Void
    let onCancel: () -> Void
    let onFinish: () -> Void

    // 操作条属于 chrome：固定深色；绿色只表示「完成」这一个语义。
    private let ink = KOKColor.chromeText
    private let green = KOKColor.success

    var body: some View {
        HStack(spacing: 2) {
            iconButton(
                "square.and.arrow.down",
                help: "完成并保存",
                tint: ink,
                disabled: !model.canFinish,
                action: onSave
            )
            iconButton(
                "xmark",
                help: "取消长截图",
                tint: ink,
                disabled: model.isFinishing,
                action: onCancel
            )
            iconButton(
                "checkmark",
                help: "完成并预览",
                tint: green,
                disabled: !model.canFinish,
                action: onFinish
            )
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: NSColor(srgbRed: 0x1B / 255, green: 0x1D / 255, blue: 0x21 / 255, alpha: 1)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .environment(\.colorScheme, .dark)
    }

    private func iconButton(
        _ symbol: String,
        help: String,
        tint: Color,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
        }
        .buttonStyle(LongScreenshotActionButtonStyle(tint: tint))
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(help)
    }
}

@MainActor
final class LongScreenshotActionBarController {
    private let model: LongScreenshotCaptureModel
    private let onSave: () -> Void
    private let onCancel: () -> Void
    private let onFinish: () -> Void
    private var panel: NSPanel?

    init(
        model: LongScreenshotCaptureModel,
        onSave: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onFinish: @escaping () -> Void
    ) {
        self.model = model
        self.onSave = onSave
        self.onCancel = onCancel
        self.onFinish = onFinish
    }

    func show(for selection: ScreenshotLongSelection) {
        let panel = LongScreenshotActionPanel(
            contentRect: NSRect(x: 0, y: 0, width: 130, height: 50),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(
            rawValue: NSWindow.Level.screenSaver.rawValue + 2
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.tabbingMode = .disallowed
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
        panel.contentView = LongScreenshotActionBarHostingView(
            rootView: LongScreenshotActionBarView(
                model: model,
                onSave: onSave,
                onCancel: onCancel,
                onFinish: onFinish
            )
        )
        panel.setFrameOrigin(
            LongScreenshotOverlayLayout.actionBarOrigin(
                size: panel.frame.size,
                selection: selection
            )
        )
        // 面板不会激活 App；先让它成为 key window，按钮的第一次点击才会直接生效，
        // 同时页面仍能通过鼠标滚轮 / 触控板滚动。
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }

    func hide() {
        panel?.close()
        panel = nil
    }
}

// MARK: - 布局

@MainActor
enum LongScreenshotOverlayLayout {
    static func selectionGlobalRect(for selection: ScreenshotLongSelection) -> CGRect {
        let screen = selection.screen
        return CGRect(
            x: screen.frame.minX + selection.rect.minX,
            y: screen.frame.minY + selection.rect.minY,
            width: selection.rect.width,
            height: selection.rect.height
        )
    }

    static func previewOrigin(
        size: CGSize,
        selection: ScreenshotLongSelection
    ) -> NSPoint {
        origin(
            size: size,
            screen: selection.screen,
            selection: selectionGlobalRect(for: selection),
            preferBottomCorners: false
        )
    }

    static func actionBarOrigin(
        size: CGSize,
        selection: ScreenshotLongSelection
    ) -> NSPoint {
        origin(
            size: size,
            screen: selection.screen,
            selection: selectionGlobalRect(for: selection),
            preferBottomCorners: true
        )
    }

    private static func origin(
        size: CGSize,
        screen: NSScreen,
        selection: CGRect,
        preferBottomCorners: Bool
    ) -> NSPoint {
        let visible = screen.visibleFrame
        let margin: CGFloat = 16
        let gap: CGFloat = 12
        let avoid = selection.insetBy(dx: -6, dy: -6)

        let maxX = max(visible.minX + margin, visible.maxX - margin - size.width)
        let maxY = max(visible.minY + margin, visible.maxY - margin - size.height)

        func clamp(_ point: NSPoint) -> NSPoint {
            NSPoint(
                x: min(max(point.x, visible.minX + margin), maxX),
                y: min(max(point.y, visible.minY + margin), maxY)
            )
        }

        func fits(_ point: NSPoint) -> Bool {
            let frame = CGRect(origin: point, size: size)
            return frame.minX >= visible.minX - 0.5
                && frame.maxX <= visible.maxX + 0.5
                && frame.minY >= visible.minY - 0.5
                && frame.maxY <= visible.maxY + 0.5
                && !frame.intersects(avoid)
        }

        let rightX = selection.maxX + gap
        let leftX = selection.minX - gap - size.width
        let aboveY = selection.maxY + gap
        let belowY = selection.minY - gap - size.height
        let topAlignedY = selection.maxY - size.height
        let bottomAlignedY = selection.minY

        let topCornerCandidates = [
            NSPoint(x: visible.maxX - margin - size.width, y: visible.maxY - margin - size.height),
            NSPoint(x: visible.minX + margin, y: visible.maxY - margin - size.height),
        ]
        let bottomCornerCandidates = [
            NSPoint(x: visible.maxX - margin - size.width, y: visible.minY + margin),
            NSPoint(x: visible.minX + margin, y: visible.minY + margin),
        ]

        let sideCandidates = [
            NSPoint(x: rightX, y: topAlignedY),
            NSPoint(x: rightX, y: bottomAlignedY),
            NSPoint(x: leftX, y: topAlignedY),
            NSPoint(x: leftX, y: bottomAlignedY),
            NSPoint(x: selection.minX, y: aboveY),
            NSPoint(x: selection.maxX - size.width, y: aboveY),
            NSPoint(x: selection.minX, y: belowY),
            NSPoint(x: selection.maxX - size.width, y: belowY),
        ]

        let preferred = preferBottomCorners
            ? bottomCornerCandidates + topCornerCandidates + sideCandidates
            : sideCandidates + topCornerCandidates + bottomCornerCandidates
        if let point = preferred.map(clamp).first(where: fits) {
            return point
        }

        let fallback = preferBottomCorners
            ? NSPoint(x: visible.maxX - margin - size.width, y: visible.minY + margin)
            : NSPoint(x: visible.maxX - margin - size.width, y: visible.maxY - margin - size.height)
        return clamp(fallback)
    }
}

// MARK: - 窗口

private final class LongScreenshotOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class LongScreenshotDisplayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class LongScreenshotActionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 操作条出现时底层 App 仍是焦点；第一次点击也要直接落到按钮上。
private final class LongScreenshotActionBarHostingView: NSHostingView<LongScreenshotActionBarView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}
