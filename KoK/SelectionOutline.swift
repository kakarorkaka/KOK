import AppKit
import SwiftUI

/// 只在 KoK 确认取到像素之后展示。窗口不接收鼠标、键盘，也不激活应用。
@MainActor
final class SelectionOutline {
    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?

    func show(_ area: CGRect?) {
        hide()
        guard let area, !area.isEmpty, area.isFiniteForOutline,
              NSScreen.screens.contains(where: { $0.frame.intersects(area) }) else { return }
        // 小图标的提示框画到图外，实际附件仍严格裁到原范围。
        let outline = min(area.width, area.height) < 48 ? area.insetBy(dx: -4, dy: -4) : area
        let window = NSPanel(contentRect: outline, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.level = .floating
        let host = NSHostingView(rootView: SelectionBorder(compact: area.width < 90 || area.height < 60))
        host.sizingOptions = []
        window.contentView = host
        window.orderFrontRegardless()
        panel = window
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1250)) } catch { return }
            self?.hide()
        }
    }

    func hide() {
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

private extension CGRect {
    var isFiniteForOutline: Bool { [minX, minY, maxX, maxY].allSatisfy(\.isFinite) }
}

struct SelectionBorder: View {
    let compact: Bool
    private let blue = Color(red: 0.06, green: 0.40, blue: 0.93)

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .strokeBorder(.white.opacity(0.92), lineWidth: 3.5)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(blue, lineWidth: 2.5))
            .overlay(alignment: .topTrailing) {
                if !compact {
                    Label("KoK", systemImage: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 4)
                        .background(blue, in: Capsule()).padding(7)
                }
            }
            .accessibilityHidden(true)
    }
}
