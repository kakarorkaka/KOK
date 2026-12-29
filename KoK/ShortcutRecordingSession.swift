import AppKit
import HotKey

/// 录制只属于一次点击和一个窗口。同步摘掉监听，再注册新键，避免下一次 ⌘W 被误录。
@MainActor
final class ShortcutRecordingSession {
    static let shared = ShortcutRecordingSession()
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var timeout: Task<Void, Never>?
    private var end: (() -> Void)?
    private var id: UUID?

    func start(window: NSWindow, action: HotKeyAction?, onEnd: @escaping () -> Void,
               onCapture: @escaping (VoiceInputShortcut) -> Void) {
        cancel()
        let token = UUID()
        id = token
        end = onEnd
        if let action {
            HotKeyManager.shared.beginRecording(action) { [weak self] in
                self?.finish(token, managerEnded: true)
            }
        } else {
            VoiceShortcutManager.shared.suspendTrigger()
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(HotKeyManager.recordingAutoAbandonSeconds))
                guard !Task.isCancelled else { return }
                self?.finish(token)
            }
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(token) }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]) { [weak self, weak window] event in
            guard let self, self.id == token else { return event }
            guard let window, window.isKeyWindow, (event.window ?? NSApp.keyWindow) === window,
                  event.type != .leftMouseDown, event.type != .rightMouseDown else {
                self.finish(token)
                return event
            }
            if event.type == .keyDown && event.keyCode == 53 {
                self.finish(token)
                return nil
            }
            guard let captured = Self.capture(event, allowFn: action == nil) else { return event }
            self.finish(token) { onCapture(captured) }
            return nil
        }
    }

    static func capture(_ event: NSEvent, allowFn: Bool) -> VoiceInputShortcut? {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.type == .flagsChanged {
            return allowFn && event.keyCode == 63 && flags.isEmpty && event.modifierFlags.contains(.function) ? .functionKey : nil
        }
        guard event.type == .keyDown, !event.isARepeat, !flags.isEmpty, event.keyCode != 53,
              let key = Key(carbonKeyCode: UInt32(event.keyCode)) else { return nil }
        return .hotKey(key, flags)
    }

    func cancel() {
        if let id { finish(id) }
    }

    private func finish(_ token: UUID, managerEnded: Bool = false, commit: (() -> Void)? = nil) {
        guard id == token else { return }
        id = nil
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver); self.resignObserver = nil }
        timeout?.cancel()
        timeout = nil
        let callback = end
        end = nil
        commit?()
        if !managerEnded, !HotKeyManager.shared.endRecording() { VoiceShortcutManager.shared.resumeTrigger() }
        callback?()
    }
}
