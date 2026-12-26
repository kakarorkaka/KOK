//
//  StatusToast.swift
//  KoK
//
//  状态栏下方的轻提示。
//
//  截图这类动作发生在别的 App 里：KoK 没有窗口、没有焦点，做完如果什么都不显示，
//  用户只能去别的 App 里粘贴一次才知道成没成功。这里给它一个明确的反馈，
//  并带上可点的下一步（去授权 / 在 Finder 中显示）。
//

import AppKit
import SwiftUI

@MainActor
final class StatusToast {
    static let shared = StatusToast()

    struct Action: Identifiable {
        let id = UUID()
        let title: String
        let perform: () -> Void
    }

    /// 由 AppDelegate 提供：状态栏按钮（提示挂在它下面）
    var anchor: (() -> NSView?)?

    private var popover: NSPopover?
    private var dismissTask: Task<Void, Never>?
    private var iconFlashToken = 0
    /// 闪图标之前的状态栏图标；恢复时原样放回，避免硬编码成旧图标。
    private var baseStatusIcon: NSImage?
    private var isFlashingIcon = false

    private init() {}

    /// 显示一条提示。带按钮时停留更久，留给用户点的时间。
    func show(
        message: String,
        systemImage: String = "checkmark.circle.fill",
        tint: Color? = nil,
        actions: [Action] = [],
        duration: TimeInterval? = nil
    ) {
        guard let anchorView = anchor?() else { return }

        dismiss()
        let resolvedTint = tint ?? KOKColor.success

        let popover = NSPopover()
        // 截图时 KoK 不在前台，.transient 会被系统立刻收掉，所以自己管关闭
        popover.behavior = .applicationDefined
        popover.animates = !KOKWindowMotion.prefersReducedMotion
        // 这条提示的底和字都跟随系统（popover 材质 + 自适应前景色），
        // 钉死深色外观，和 App 其余的深色 chrome 一致，避免浅色外观下配色对不上。
        popover.appearance = NSAppearance(named: .darkAqua)

        let view = StatusToastView(
            message: message,
            systemImage: systemImage,
            tint: resolvedTint,
            actions: actions,
            onClose: { [weak self] in self?.dismiss() }
        )
        popover.contentViewController = NSHostingController(rootView: view)
        popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        self.popover = popover

        // 带下一步动作的提示不能自己消失：用户可能正在读，或刚把鼠标移过去。
        if let seconds = duration ?? (actions.isEmpty ? 3.5 : nil) {
            dismissTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.dismiss()
            }
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        popover?.performClose(nil)
        popover = nil
    }

    /// 状态栏图标短暂换成一个符号，给一个不抢焦点的视觉反馈。
    func flashStatusIcon(
        symbol: String = "checkmark.circle.fill",
        seconds: TimeInterval = 1.2
    ) {
        guard let button = anchor?() as? NSStatusBarButton else { return }
        if !isFlashingIcon {
            baseStatusIcon = button.image
            isFlashingIcon = true
        }

        iconFlashToken += 1
        let token = iconFlashToken
        let flashImage = NSImage(systemSymbolName: symbol, accessibilityDescription: "KoK")
        flashImage?.isTemplate = true
        button.image = flashImage

        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self, weak button] in
            guard let self, self.iconFlashToken == token else { return }
            button?.image = self.baseStatusIcon
            self.baseStatusIcon = nil
            self.isFlashingIcon = false
        }
    }
}

private struct StatusToastView: View {
    let message: String
    let systemImage: String
    let tint: Color
    let actions: [StatusToast.Action]
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: systemImage)
                    .foregroundColor(tint)
                    // 纯装饰：信息量都在下面的文字里，别让读屏多念一遍符号名。
                    .accessibilityHidden(true)
                Text(message)
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                ForEach(actions) { action in
                    Button(action.title) {
                        // 先关掉这条，再执行动作：动作里可能又要弹一条新的
                        onClose()
                        action.perform()
                    }
                    .controlSize(.small)
                }

                Spacer(minLength: 0)

                Button("知道了") { onClose() }
                    .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 280, alignment: .leading)
    }
}
