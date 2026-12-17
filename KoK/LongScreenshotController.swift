//
//  LongScreenshotController.swift
//  KoK
//
//  长截图的会话控制：HUD、全局回车/Esc、抓帧引擎，以及结束后的结果窗口。
//

import AppKit
import Combine
import CoreGraphics
import SwiftUI

@MainActor
final class LongScreenshotHUDModel: ObservableObject {
    @Published var frameCount = 0
    @Published var acceptedShiftCount = 0
    @Published var warning: String?
    @Published var isFinishing = false

    var canFinish: Bool {
        frameCount > 0 && !isFinishing
    }

    func markEnding() {
        isFinishing = true
    }
}

private struct LongScreenshotCancelButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.black.opacity(0.72))
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(
                Color.black.opacity(configuration.isPressed ? 0.11 : 0.055),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.black.opacity(0.08), lineWidth: 1)
            )
    }
}

private struct LongScreenshotFinishButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(
                Color(red: 0.13, green: 0.78, blue: 0.40)
                    .opacity(configuration.isPressed ? 0.82 : 1),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .opacity(isEnabled ? 1 : 0.4)
    }
}

struct LongScreenshotHUDView: View {
    @ObservedObject var model: LongScreenshotHUDModel
    let onCancel: () -> Void
    let onFinish: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.black.opacity(0.06))
                        .frame(width: 34, height: 34)
                    Image(systemName: "scroll")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(red: 0.12, green: 0.13, blue: 0.16))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("长截图")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 0.12, green: 0.13, blue: 0.16))
                    Text("请慢慢向下滚动页面；完成后按 ↩ 或点完成")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.black.opacity(0.55))
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button("取消") {
                    onCancel()
                }
                .buttonStyle(LongScreenshotCancelButtonStyle())
                .disabled(model.isFinishing)

                Button(model.isFinishing ? "正在结束…" : "完成") {
                    onFinish()
                }
                .buttonStyle(LongScreenshotFinishButtonStyle())
                .disabled(!model.canFinish)
            }

            HStack(spacing: 4) {
                if let warning = model.warning, !warning.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.orange)
                    Text(warning)
                        .foregroundStyle(Color.orange)
                        .lineLimit(1)
                } else if model.isFinishing {
                    Text("正在生成长图…")
                        .foregroundStyle(Color.black.opacity(0.5))
                } else if model.frameCount == 0 {
                    Text("请开始滚动")
                        .foregroundStyle(Color.black.opacity(0.5))
                } else {
                    Text("已采集 \(model.frameCount) 帧 · 已拼入 \(model.acceptedShiftCount) 段")
                        .foregroundStyle(Color.black.opacity(0.5))
                }
            }
            .font(.system(size: 10.5, weight: .medium))
            .frame(height: 14, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 540, height: 86, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.black.opacity(0.10), lineWidth: 1)
        )
        .environment(\.colorScheme, .light)
    }
}

@MainActor
final class LongScreenshotHUDController {
    let model: LongScreenshotHUDModel
    private let panel: NSPanel

    init(
        model: LongScreenshotHUDModel,
        onCancel: @escaping () -> Void,
        onFinish: @escaping () -> Void
    ) {
        self.model = model
        let panel = LongScreenshotHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 86),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        self.panel = panel
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.tabbingMode = .disallowed
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.sharingType = .none
        panel.contentView = NSHostingView(
            rootView: LongScreenshotHUDView(
                model: model,
                onCancel: onCancel,
                onFinish: onFinish
            )
        )
    }

    func show(for selection: ScreenshotLongSelection) {
        let screen = selection.screen
        let visible = screen.visibleFrame
        let selectionGlobal = CGRect(
            x: screen.frame.minX + selection.rect.minX,
            y: screen.frame.minY + selection.rect.minY,
            width: selection.rect.width,
            height: selection.rect.height
        )
        let gap: CGFloat = 12
        let size = panel.frame.size

        func origin(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(
                x: min(max(x, visible.minX), max(visible.minX, visible.maxX - size.width)),
                y: min(max(y, visible.minY), max(visible.minY, visible.maxY - size.height))
            )
        }

        func fits(_ point: NSPoint) -> Bool {
            let frame = CGRect(origin: point, size: size)
            return frame.minX >= visible.minX - 0.5
                && frame.maxX <= visible.maxX + 0.5
                && frame.minY >= visible.minY - 0.5
                && frame.maxY <= visible.maxY + 0.5
                && !frame.intersects(selectionGlobal.insetBy(dx: -6, dy: -6))
        }

        let candidates: [NSPoint] = [
            origin(selectionGlobal.minX, selectionGlobal.minY - size.height - gap),
            origin(selectionGlobal.minX, selectionGlobal.maxY + gap),
            origin(selectionGlobal.minX - size.width - gap, selectionGlobal.minY),
            origin(selectionGlobal.maxX + gap, selectionGlobal.minY),
            origin(visible.minX + 16, visible.minY + 16),
            origin(visible.maxX - size.width - 16, visible.minY + 16),
            origin(visible.minX + 16, visible.maxY - size.height - 16),
            origin(visible.maxX - size.width - 16, visible.maxY - size.height - 16),
        ]

        let chosen = candidates.first(where: fits)
            ?? origin(visible.minX + 16, visible.maxY - size.height - 16)
        panel.setFrameOrigin(chosen)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }
}

private final class LongScreenshotHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class LongScreenshotController {
    static let shared = LongScreenshotController()

    private var sessionID: UUID?
    private var engine: LongScreenshotEngine?
    private var hud: LongScreenshotHUDController?
    private var hudModel: LongScreenshotHUDModel?
    private var keyMonitor: LongScreenshotKeyMonitor?
    private var isFinishing = false
    private var pausedHotKeys = false

    var isActive: Bool {
        sessionID != nil || engine != nil
    }

    private init() {}

    func start(selection: ScreenshotLongSelection) {
        guard !isActive else { return }
        guard let spec = makeSpec(selection) else {
            StatusToast.shared.show(
                message: "无法开始长截图：没有找到可用的显示器",
                systemImage: "exclamationmark.triangle.fill",
                tint: KOKColor.warning
            )
            return
        }

        let sessionID = UUID()
        self.sessionID = sessionID
        isFinishing = false

        HotKeyManager.shared.pause()
        pausedHotKeys = true
        FunctionKeyMonitor.shared.setEnabled(false)

        let model = LongScreenshotHUDModel()
        let hud = LongScreenshotHUDController(
            model: model,
            onCancel: { [weak self] in self?.requestCancel() },
            onFinish: { [weak self] in self?.requestFinish() }
        )
        self.hudModel = model
        self.hud = hud
        hud.show(for: selection)

        let keyMonitor = LongScreenshotKeyMonitor()
        keyMonitor.start(
            onFinish: { [weak self] in self?.requestFinish() },
            onCancel: { [weak self] in self?.requestCancel() }
        )
        self.keyMonitor = keyMonitor

        let engine = LongScreenshotEngine(
            spec: spec,
            progress: { [weak self] progress in
                self?.handle(progress: progress, sessionID: sessionID)
            },
            completion: { [weak self] result in
                self?.handle(result: result, sessionID: sessionID)
            }
        )
        self.engine = engine
        engine.start()
    }

    private func makeSpec(_ selection: ScreenshotLongSelection) -> LongScreenshotCaptureSpec? {
        guard selection.rect.width >= 8,
              selection.rect.height >= 8,
              selection.scale > 0,
              let screenNumber = selection.screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")
              ] as? NSNumber
        else {
            return nil
        }

        let pixelWidth = Int((selection.rect.width * selection.scale).rounded())
        let pixelHeight = Int((selection.rect.height * selection.scale).rounded())
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }

        let sourceRect = CGRect(
            x: selection.rect.minX,
            y: selection.screen.frame.height - selection.rect.maxY,
            width: selection.rect.width,
            height: selection.rect.height
        )
        guard sourceRect.minX >= 0,
              sourceRect.minY >= 0,
              sourceRect.maxX <= selection.screen.frame.width,
              sourceRect.maxY <= selection.screen.frame.height
        else {
            return nil
        }

        return LongScreenshotCaptureSpec(
            displayID: CGDirectDisplayID(screenNumber.uint32Value),
            sourceRect: sourceRect,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            interval: 0.08
        )
    }

    private func handle(progress: LongScreenshotProgress, sessionID: UUID) {
        guard self.sessionID == sessionID, let model = hudModel else { return }
        model.frameCount = progress.frameCount
        model.acceptedShiftCount = progress.acceptedShiftCount
        model.warning = progress.warning
    }

    private func handle(
        result: Result<LongScreenshotCaptureResult, LongScreenshotError>,
        sessionID: UUID
    ) {
        guard self.sessionID == sessionID else { return }
        cleanup()

        switch result {
        case .success(let capture):
            LongScreenshotPreviewWindowController.shared.show(capture)
        case .failure(let error):
            guard error != .cancelled else { return }
            StatusToast.shared.show(
                message: error.localizedDescription,
                systemImage: "exclamationmark.triangle.fill",
                tint: KOKColor.warning
            )
        }
    }

    private func requestFinish() {
        guard !isFinishing, let engine, let model = hudModel, model.canFinish else { return }
        isFinishing = true
        keyMonitor?.stop()
        model.markEnding()
        engine.finish()
    }

    private func requestCancel() {
        guard !isFinishing, let engine else { return }
        isFinishing = true
        keyMonitor?.stop()
        hudModel?.markEnding()
        engine.cancel()
    }

    private func cleanup() {
        hud?.hide()
        keyMonitor?.stop()
        engine = nil
        hud = nil
        hudModel = nil
        keyMonitor = nil
        sessionID = nil
        isFinishing = false

        if pausedHotKeys {
            HotKeyManager.shared.resume()
            pausedHotKeys = false
        }
        FunctionKeyMonitor.shared.ensureRunningIfEnabled()
    }
}
