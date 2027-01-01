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
        popover.appearance = NSApp.appearance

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
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: systemImage)
                    .font(KOKType.body)
                    .foregroundStyle(tint)
                    .frame(height: 22)
                    .accessibilityHidden(true)
                Text(message)
                    .font(KOKType.bubble)
                    .lineSpacing(3)
                    .foregroundStyle(KOKColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 3)
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(KOKColor.inkSecondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(IconButtonStyle())
                .accessibilityLabel("关闭提示")
                .help("关闭提示")
            }
            if !actions.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { buttons }
                    VStack(alignment: .leading, spacing: 6) { buttons }
                }
                .padding(.leading, 22)
            }
        }
        .padding(12)
        .frame(width: 280, alignment: .leading)
    }

    private var buttons: some View {
        ForEach(actions) { action in
            Button(action.title) {
                // 先关闭，后续动作可能再次显示提示。
                onClose()
                action.perform()
            }
            .buttonStyle(KOKSubtleButtonStyle())
        }
    }
}
