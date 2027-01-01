import AppKit
import Carbon

/// 一次物理 Fn 按压只归一个入口所有。组合键和取消都不能降级为点按。
@MainActor
final class FnPress {
    nonisolated static let threshold: Duration = .milliseconds(300)
    private var timer: Task<Void, Never>?
    private var tap: (() -> Void)?
    private var finish: ((Bool) -> Void)?
    private var generation = 0
    private var deadline: ContinuousClock.Instant?

    var active: Bool { tap != nil || finish != nil || timer != nil }

    func begin(after delay: Duration = FnPress.threshold, tap: @escaping () -> Void,
               hold: (() -> Bool)?, finish: @escaping (Bool) -> Void) {
        guard !active else { return }
        self.tap = tap
        guard let hold else { return } // 正在听写时，下一次按键只能结束听写。
        let token = generation
        let due = ContinuousClock.now.advanced(by: delay)
        deadline = due
        timer = Task { [weak self] in
            do { try await Task.sleep(until: due, clock: .continuous) } catch { return }
            guard let self, !Task.isCancelled, self.generation == token else { return }
            self.tap = nil
            self.timer = nil
            if hold() {
                if self.generation == token { self.finish = finish }
                else { finish(true) }
            }
        }
    }

    func end(cancelled: Bool = false) {
        generation &+= 1
        timer?.cancel()
        timer = nil
        // 主线程忙时松开事件可能早于已到期的长按任务。此时不能启动听写。
        let inTime = deadline.map { ContinuousClock.now < $0 } ?? true
        deadline = nil
        let tap = self.tap, finish = self.finish
        self.tap = nil
        self.finish = nil
        if let finish { finish(cancelled) }
        else if !cancelled && inTime { tap?() }
    }
}

extension VoiceTypingController.FnMode {
    static func resolve(_ stored: String, for shortcut: VoiceInputShortcut) -> Self {
        let mode = Self(rawValue: stored) ?? .smart
        return mode == .smart && shortcut != .functionKey ? .toggle : mode
    }

    var detail: String {
        switch self {
        case .smart: "点按听写，再按结束。按住让 AI 处理选中的内容。"
        case .toggle: "按一次开始听写，再按一次输入文字"
        case .hold: "按住说话，松开输入文字"
        }
    }
}

/// 长按只在确认手势时读取材料。按下时记录位置，防止启动浮窗后鼠标落在另一张图上。
@MainActor
struct FnOrigin {
    let application: NSRunningApplication
    let mouse: CGPoint
    let revision: Int
    let motion: Int
    let screenshot: Bool

    init?() {
        guard let source = NSWorkspace.shared.frontmostApplication, !IsSecureEventInputEnabled() else { return nil }
        application = source
        mouse = NSEvent.mouseLocation
        revision = PointedSelection.shared.revision
        motion = PointedSelection.shared.motion
        screenshot = ScreenshotCapture.isActive
    }

    var valid: Bool {
        guard !IsSecureEventInputEnabled(), !application.isTerminated,
              application == NSWorkspace.shared.frontmostApplication,
              screenshot == ScreenshotCapture.isActive else { return false }
        return screenshot || (revision == PointedSelection.shared.revision && motion == PointedSelection.shared.motion)
    }
}
