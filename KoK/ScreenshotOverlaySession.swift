//
//  ScreenshotOverlaySession.swift
//  KoK
//
//  一次截图浮层的生命周期：冻结画面 → 多屏窗口 → 等用户完成 → 收尾并恢复焦点。
//

import AppKit
import UniformTypeIdentifiers

@MainActor
final class ScreenshotOverlaySession {
    private let screens: [ScreenshotScreen]
    private var windows: [ScreenshotOverlayWindow] = []
    private var views: [ScreenshotOverlayView] = []
    private var continuation: CheckedContinuation<ScreenshotOutcome, Error>?
    private var previousApp: NSRunningApplication?
    private var keyMonitor: Any?
    private var inactiveEscapeMonitor: Any?
    private var pausedHotkeys = false
    private var isSavePanelOpen = false
    private var isFinished = false

    init(screens: [ScreenshotScreen]) {
        self.screens = screens
    }

    func run() async throws -> ScreenshotOutcome {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            present()
        }
    }

    // MARK: - 展示

    private func present() {
        guard !screens.isEmpty else {
            finish(.failure(ScreenshotCapture.CaptureError.failed("没有可用的显示器")))
            return
        }

        previousApp = NSWorkspace.shared.frontmostApplication
        ShortcutRecordingSession.shared.cancel()
        if !HotKeyManager.shared.isRecording {
            // 选区期间所有全局快捷键（含可自定义的语音输入）都停下来。
            VoiceShortcutManager.shared.suspendTrigger()
            pausedHotkeys = true
        }

        for (index, capture) in screens.enumerated() {
            let window = ScreenshotOverlayWindow(
                contentRect: capture.screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isOpaque = true
            window.backgroundColor = .black
            window.hasShadow = false
            window.isMovable = false
            window.isMovableByWindowBackground = false
            window.isReleasedWhenClosed = false
            window.level = .screenSaver
            window.collectionBehavior = [
                .canJoinAllSpaces,
                .fullScreenAuxiliary,
                .stationary,
                .ignoresCycle,
            ]
            window.acceptsMouseMovedEvents = true
            window.isRestorable = false
            window.tabbingMode = .disallowed

            let view = ScreenshotOverlayView(screen: capture, screenIndex: index)
            view.delegate = self
            window.contentView = view

            windows.append(window)
            views.append(view)
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !self.isFinished, !self.isSavePanelOpen else { return event }
            if event.keyCode == 53 { return self.handleEscape(event) ? nil : event }
            guard let view = self.view(for: event.window) else { return event }
            return view.handleKeyDown(event) ? nil : event
        }
        // 菜单栏应用的浮层可能可见却没有键盘焦点。仅在截图期间兜底，不请求额外权限。
        if AXIsProcessTrusted() {
            inactiveEscapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53, !NSApp.isActive else { return }
                _ = self?.handleEscape(event)
            }
        }

        let mouseLocation = NSEvent.mouseLocation
        let initialIndex = screens.firstIndex { $0.screen.frame.contains(mouseLocation) } ?? 0

        NSApp.activate()
        for window in windows {
            window.orderFrontRegardless()
        }
        let initialWindow = windows[initialIndex]
        initialWindow.makeKeyAndOrderFront(nil)
        initialWindow.makeFirstResponder(views[initialIndex])
    }

    private func view(for window: NSWindow?) -> ScreenshotOverlayView? {
        guard let window else { return nil }
        return views.first { $0.window === window }
    }

    private func handleEscape(_ event: NSEvent) -> Bool {
        guard !isFinished, !isSavePanelOpen else { return false }
        guard !event.isARepeat else { return true }
        // 无窗口事件、工具栏获得焦点、或事件仍指向设置窗口时也要找到实际浮层。
        let target = Self.escapeTarget(eventView: view(for: event.window), keyView: view(for: NSApp.keyWindow),
                                       visibleViews: views.filter { $0.window?.isVisible == true },
                                       savePanelOpen: isSavePanelOpen)
        return target?.handleKeyDown(event) ?? false
    }

    static func escapeTarget<T: Equatable>(eventView: T?, keyView: T?, visibleViews: [T], savePanelOpen: Bool) -> T? {
        guard !savePanelOpen else { return nil }
        if let eventView, visibleViews.contains(eventView) { return eventView }
        if let keyView, visibleViews.contains(keyView) { return keyView }
        return visibleViews.first
    }

    // MARK: - 收尾

    private func finish(_ result: Result<ScreenshotOutcome, Error>) {
        guard !isFinished else { return }
        isFinished = true
        cleanup()

        guard let continuation else { return }
        self.continuation = nil
        switch result {
        case .success(let outcome):
            continuation.resume(returning: outcome)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }

    private func cleanup() {
        if let inactiveEscapeMonitor {
            NSEvent.removeMonitor(inactiveEscapeMonitor)
            self.inactiveEscapeMonitor = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }

        views.forEach { $0.discardTextEditing() }
        for window in windows {
            window.close()
        }
        windows.removeAll()
        views.removeAll()

        NSCursor.arrow.set()

        if pausedHotkeys {
            VoiceShortcutManager.shared.resumeTrigger()
            pausedHotkeys = false
        }

        if let previousApp,
           previousApp.bundleIdentifier != Bundle.main.bundleIdentifier,
           !previousApp.isTerminated {
            previousApp.activate()
        }
    }
}

// MARK: - 窗口

private final class ScreenshotOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - 视图回调

extension ScreenshotOverlaySession: ScreenshotOverlayViewDelegate {
    func overlayViewDidBeginSelection(_ view: ScreenshotOverlayView) {
        guard !isFinished else { return }
        view.window?.makeKeyAndOrderFront(nil)
        view.window?.makeFirstResponder(view)
    }

    func overlayViewDidFinishSelection(_ view: ScreenshotOverlayView) {
        guard !isFinished else { return }
        for window in windows where window.contentView !== view {
            window.orderOut(nil)
        }
        view.window?.makeKeyAndOrderFront(nil)
        view.window?.makeFirstResponder(view)
    }

    func overlayViewDidRequestCopy(_ view: ScreenshotOverlayView) {
        guard !isFinished else { return }
        guard let output = view.makeFinalOutput() else {
            finish(.failure(ScreenshotCapture.CaptureError.failed("无法生成截图")))
            return
        }
        do {
            let result = try ScreenshotCapture.writeToPasteboard(output)
            finish(.success(.copied(result)))
        } catch {
            finish(.failure(error))
        }
    }

    func overlayViewDidRequestSave(_ view: ScreenshotOverlayView) {
        guard !isFinished, !isSavePanelOpen else { return }
        guard let window = view.window else {
            finish(.failure(ScreenshotCapture.CaptureError.failed("找不到截图窗口")))
            return
        }
        guard let output = view.makeFinalOutput() else {
            finish(.failure(ScreenshotCapture.CaptureError.failed("无法生成截图")))
            return
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "KoK 截图 \(Self.timestamp()).png"

        isSavePanelOpen = true
        panel.beginSheetModal(for: window) { [weak self] response in
            Task { @MainActor in
                guard let self, !self.isFinished else { return }
                self.isSavePanelOpen = false
                if response == .OK, let url = panel.url {
                    do {
                        try output.pngData.write(to: url, options: .atomic)
                        Diagnostics.log(
                            "screenshot: 已保存  \(output.pixelWidth)×\(output.pixelHeight)"
                                + "  \(output.pngData.count / 1024) KB  \(url.path)"
                        )
                        self.finish(.success(.saved(url)))
                    } catch {
                        self.finish(
                            .failure(
                                ScreenshotCapture.CaptureError.failed(
                                    "保存截图失败：\(error.localizedDescription)"
                                )
                            )
                        )
                    }
                } else {
                    window.makeKeyAndOrderFront(nil)
                    window.makeFirstResponder(view)
                }
            }
        }
    }

    func overlayViewDidRequestContext(_ view: ScreenshotOverlayView) {
        guard !isFinished else { return }
        guard let output = view.makeFinalOutput() else {
            finish(.failure(ScreenshotCapture.CaptureError.failed("无法生成截图")))
            return
        }
        finish(.success(.context(output)))
    }

    func overlayViewDidRequestTranslate(_ view: ScreenshotOverlayView) {
        guard !isFinished else { return }
        guard let output = view.makeBaseOutput() else {
            finish(.failure(ScreenshotCapture.CaptureError.failed("无法生成截图")))
            return
        }
        finish(.success(.translate(output)))
    }

    func overlayViewDidRequestLongScreenshot(_ view: ScreenshotOverlayView) {
        guard !isFinished else { return }
        guard let selection = view.makeLongScreenshotSelection() else {
            finish(.failure(ScreenshotCapture.CaptureError.failed("无法确定长截图选区")))
            return
        }
        finish(.success(.longScreenshot(selection)))
    }

    func overlayViewDidRequestCancel(_ view: ScreenshotOverlayView) {
        guard !isFinished else { return }
        finish(.failure(ScreenshotCapture.CaptureError.cancelled))
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: Date())
    }
}
