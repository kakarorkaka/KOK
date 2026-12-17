//
//  LongScreenshotController.swift
//  KoK
//
//  长截图的会话控制：选区框、实时预览、操作条、全局回车/Esc、抓帧引擎，
//  以及结束后的结果窗口。
//

import AppKit
import CoreGraphics
import Foundation

@MainActor
final class LongScreenshotController {
    static let shared = LongScreenshotController()

    private var sessionID: UUID?
    private var engine: LongScreenshotEngine?
    private var model: LongScreenshotCaptureModel?
    private var selectionOverlay: LongScreenshotSelectionOverlayController?
    private var livePreview: LongScreenshotLivePreviewController?
    private var actionBar: LongScreenshotActionBarController?
    private var keyMonitor: LongScreenshotKeyMonitor?
    private var isFinishing = false
    private var saveAfterFinish = false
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
        saveAfterFinish = false

        HotKeyManager.shared.pause()
        pausedHotKeys = true
        FunctionKeyMonitor.shared.setEnabled(false)

        let model = LongScreenshotCaptureModel()
        self.model = model

        let selectionOverlay = LongScreenshotSelectionOverlayController()
        self.selectionOverlay = selectionOverlay
        selectionOverlay.show(for: selection)

        let livePreview = LongScreenshotLivePreviewController(model: model)
        self.livePreview = livePreview
        livePreview.show(for: selection)

        let actionBar = LongScreenshotActionBarController(
            model: model,
            onSave: { [weak self] in self?.requestFinish(saveAfter: true) },
            onCancel: { [weak self] in self?.requestCancel() },
            onFinish: { [weak self] in self?.requestFinish(saveAfter: false) }
        )
        self.actionBar = actionBar
        actionBar.show(for: selection)

        let keyMonitor = LongScreenshotKeyMonitor()
        keyMonitor.start(
            onFinish: { [weak self] in self?.requestFinish(saveAfter: false) },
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
        guard self.sessionID == sessionID, let model else { return }
        model.frameCount = progress.frameCount
        model.acceptedShiftCount = progress.acceptedShiftCount
        model.warning = progress.warning
        model.pixelWidth = progress.pixelWidth
        model.pixelHeight = progress.pixelHeight
        if let preview = progress.previewImage {
            model.previewImage = NSImage(
                cgImage: preview,
                size: NSSize(width: preview.width, height: preview.height)
            )
        }
    }

    private func handle(
        result: Result<LongScreenshotCaptureResult, LongScreenshotError>,
        sessionID: UUID
    ) {
        guard self.sessionID == sessionID else { return }
        let shouldSave = saveAfterFinish
        cleanup()

        switch result {
        case .success(let capture):
            LongScreenshotPreviewWindowController.shared.show(
                capture,
                autoSave: shouldSave
            )
        case .failure(let error):
            guard error != .cancelled else { return }
            StatusToast.shared.show(
                message: error.localizedDescription,
                systemImage: "exclamationmark.triangle.fill",
                tint: KOKColor.warning
            )
        }
    }

    private func requestFinish(saveAfter: Bool) {
        guard !isFinishing, let engine, let model, model.canFinish else { return }
        isFinishing = true
        saveAfterFinish = saveAfter
        keyMonitor?.stop()
        model.markEnding()
        engine.finish()
    }

    private func requestCancel() {
        guard !isFinishing, let engine else { return }
        isFinishing = true
        saveAfterFinish = false
        keyMonitor?.stop()
        model?.markEnding()
        engine.cancel()
    }

    private func cleanup() {
        selectionOverlay?.hide()
        livePreview?.hide()
        actionBar?.hide()
        keyMonitor?.stop()

        engine = nil
        model = nil
        selectionOverlay = nil
        livePreview = nil
        actionBar = nil
        keyMonitor = nil
        sessionID = nil
        isFinishing = false
        saveAfterFinish = false

        if pausedHotKeys {
            HotKeyManager.shared.resume()
            pausedHotKeys = false
        }
        FunctionKeyMonitor.shared.ensureRunningIfEnabled()
    }
}
