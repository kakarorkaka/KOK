//
//  WriteBack.swift
//  KoK
//
//  把一段文字写回某个 App 的当前位置。
//
//  三条路径共用同一条路：翻译卡的「替换原处」、问答回答的「写回原处」、
//  说话落字的「插入光标」。它们本来各写了一遍「借剪贴板 → 激活来源 App →
//  确认它真的回到前台 → 模拟 ⌘V → 把用户原来的剪贴板还回去」，
//  行为一旦有出入，用户就会在某个 App 里丢字。现在只有这一份。
//
//  三条铁律：
//  1. 目标没回到前台就不粘——宁可把文字留在剪贴板并告诉用户，也不让它落进别的窗口。
//  2. 剪贴板用完必须还回去，而且只在「还是我们写进去的那一版」时才还。
//  3. 任何一步失败都要如实返回，由调用方决定说什么；这里不吞错、不假装成功。
//

import AppKit
import ApplicationServices
import Carbon

@MainActor
enum WriteBack {

    /// 两次粘贴可能落在同一恢复延迟内。只有本进程仍持有同一版剪贴板时，
    /// 才沿用第一次借用前的快照；用户中途复制会自然开启新的一轮。
    private struct PendingRestore {
        let changeCount: Int
        let original: ClipboardSnapshot
        let task: Task<Void, Never>
    }
    private static var pending: [NSPasteboard.Name: PendingRestore] = [:]

    /// 再次划词或截图时，不能把尚未归还的临时译文误当成用户原来的剪贴板。
    /// 只继承同一版本；用户后来复制的内容始终优先。原延迟任务保留到真正发生下一次写入。
    static func originalSnapshot(on pasteboard: NSPasteboard) -> ClipboardSnapshot {
        if let previous = pending[pasteboard.name], previous.changeCount == pasteboard.changeCount {
            return previous.original
        }
        return ClipboardSnapshot(pasteboard)
    }

    static func waitForPendingPaste(on pasteboard: NSPasteboard) async {
        while hasPendingPaste(on: pasteboard) {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
        }
    }

    static func hasPendingPaste(on pasteboard: NSPasteboard) -> Bool {
        pending[pasteboard.name]?.changeCount == pasteboard.changeCount
    }

    enum Mode {
        case replaceSelection
        case insertAtCaret
    }

    /// 写回的结果。调用方据此决定提示文案与兜底动作。
    enum Outcome: Equatable {
        /// 已经粘贴进目标 App（用户可以在目标 App 里按 ⌘Z 撤销）
        case written
        /// 目标 App 不存在或已经退出
        case noTarget
        /// 没有「辅助功能」权限，模拟不了 ⌘V
        case needsAccessibility
        /// 目标 App 开着安全输入（密码框等），系统不允许模拟按键
        case secureInput
        /// 目标未回到前台，或无法确认插入点
        case notActivated
    }

    /// 写回过程依赖的系统能力。抽出来是为了能在单元测试里跑完整条路径，
    /// 而不去真的激活别的 App、真的发 ⌘V、真的动用户的剪贴板。
    struct Environment {
        var isAccessibilityTrusted: () -> Bool = { Permissions.accessibilityTrusted }
        var isSecureInputEnabled: () -> Bool = { IsSecureEventInputEnabled() }
        var frontmost: () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
        var activate: (NSRunningApplication) -> Void = { $0.activate() }
        var paste: (() -> Void)? = nil
        var hasInsertionPoint: (pid_t) -> Bool = { pid in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
            return WriteBackTarget.capture(in: app, caretOnly: true)?.isCaret == true
        }
        var verifyOrigin: (WriteBackTarget) -> Bool = { $0.stillMatches() }
        /// 等目标 App 回到前台的最长时间
        var activationTimeout: TimeInterval = 0.8
        /// 轮询前台 App 的间隔
        var activationPollInterval: TimeInterval = 0.1
        /// 确认目标在前台后、真正粘贴前再等一小会儿：
        /// 窗口刚被激活时，有的 App 还没准备好接收 ⌘V
        var settleDelay: TimeInterval = 0.12
        /// 粘贴后多久把用户原来的剪贴板还回去
        var clipboardRestoreDelay: TimeInterval = 1.2

        static let live = Environment()

        /// 目标 App 一直都在前台、KoK 从没抢过焦点（说话落字）：
        /// 不需要再等它准备好接收 ⌘V，粘贴要尽量快。
        var mayActivate = true
        static let targetAlreadyFocused = Environment(settleDelay: 0, mayActivate: false)
    }

    /// 把 `text` 写回 `target` 当前的焦点位置（目标里还有选区时即替换该选区）。
    ///
    /// 调用方负责在调用前把 KoK 自己的面板让开（否则激活目标 App 会失败）。
    @discardableResult
    static func write(
        _ text: String,
        into target: NSRunningApplication?,
        mode: Mode = .insertAtCaret,
        origin: WriteBackTarget? = nil,
        pasteboard: NSPasteboard = .general,
        environment injected: Environment? = nil
    ) async -> Outcome {
        let environment = injected ?? .live
        guard !Task.isCancelled else { return .notActivated }
        while SelectionProvider.borrowingClipboard && pasteboard.name == NSPasteboard.general.name {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return .notActivated }
        }
        guard let target, !target.isTerminated else { return .noTarget }
        if let origin {
            guard origin.app == target, origin.isCaret == (mode == .insertAtCaret) else { return .notActivated }
        } else if mode == .replaceSelection { return .notActivated }
        guard environment.isAccessibilityTrusted() else { return .needsAccessibility }
        guard !environment.isSecureInputEnabled() else { return .secureInput }

        guard await bringToFront(target, environment: environment) else { return .notActivated }

        if environment.settleDelay > 0 {
            try? await Task.sleep(nanoseconds: UInt64(environment.settleDelay * 1_000_000_000))
            // 等的这段时间里用户可能又切走了；再确认一次，粘之前必须是它在前台
            guard environment.frontmost()?.processIdentifier == target.processIdentifier else {
                return .notActivated
            }
        }

        while SelectionProvider.borrowingClipboard && pasteboard.name == NSPasteboard.general.name {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return .notActivated }
        }
        let name = pasteboard.name
        let initialVersion = pasteboard.changeCount
        let snapshot = originalSnapshot(on: pasteboard)
        // 仅无界面抢焦点的听写允许现场确认光标。翻译与问答必须比对原控件和原选区。
        let confirmed = origin.map(environment.verifyOrigin) ?? environment.hasInsertionPoint(target.processIdentifier)
        guard confirmed, !Task.isCancelled, !target.isTerminated,
              environment.frontmost()?.processIdentifier == target.processIdentifier else { return .notActivated }
        guard environment.isAccessibilityTrusted() else { return .needsAccessibility }
        guard !environment.isSecureInputEnabled() else { return .secureInput }
        guard pasteboard.changeCount == initialVersion else { return .notActivated }
        pending.removeValue(forKey: name)?.task.cancel()
        let clearedVersion = pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            snapshot.restoreIfUnchanged(expected: clearedVersion, to: pasteboard)
            return .notActivated
        }
        let writtenChangeCount = pasteboard.changeCount

        // 文字已经出去了，恢复剪贴板不该让调用方再干等一秒多。
        let restoreDelay = environment.clipboardRestoreDelay
        let restorePasteboard = pasteboard
        let task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(restoreDelay * 1_000_000_000))
            guard !Task.isCancelled, pending[name]?.changeCount == writtenChangeCount else { return }
            pending[name] = nil
            snapshot.restoreIfUnchanged(expected: writtenChangeCount, to: restorePasteboard)
        }
        pending[name] = PendingRestore(changeCount: writtenChangeCount, original: snapshot, task: task)
        if let paste = environment.paste {
            paste()
        } else if !SelectionProvider.simulatePaste() {
            pending.removeValue(forKey: name)?.task.cancel()
            snapshot.restoreIfUnchanged(expected: writtenChangeCount, to: pasteboard)
            return .notActivated
        }

        return .written
    }

    /// 目标不在前台就先激活它，并等它真的回到前台。
    /// 「已经激活」不算数：有的 App 被 activate() 之后要过一会儿才真正接管焦点。
    private static func bringToFront(
        _ target: NSRunningApplication,
        environment: Environment
    ) async -> Bool {
        let isTargetFrontmost = {
            environment.frontmost()?.processIdentifier == target.processIdentifier
        }
        if isTargetFrontmost() { return true }
        guard environment.mayActivate else { return false }

        environment.activate(target)

        let deadline = Date().addingTimeInterval(environment.activationTimeout)
        while !Task.isCancelled, Date() < deadline {
            try? await Task.sleep(
                nanoseconds: UInt64(environment.activationPollInterval * 1_000_000_000)
            )
            if isTargetFrontmost() { return true }
        }
        return false
    }
}
