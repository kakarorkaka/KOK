import SwiftUI
import AppKit

@MainActor
final class VoiceActionResultPanel: PanelController {
    static let shared = VoiceActionResultPanel()
    override var preferredWidth: CGFloat { 440 }
    override var preferredHeight: CGFloat { 246 }
    override var minimumSize: NSSize { NSSize(width: 340, height: 190) }

    func present(_ text: String, title: String, needsAccessibility: Bool = false) {
        if panel == nil { makePanel() }
        panel?.isMovableByWindowBackground = true
        installContent(
            VStack(alignment: .leading, spacing: 14) {
                Label(title, systemImage: needsAccessibility ? "accessibility" : "text.alignleft")
                    .font(KOKType.title).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                ScrollView {
                    Text(verbatim: text).font(KOKType.body).lineSpacing(5).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("关闭") { [weak self] in self?.hideWindow() }
                        .buttonStyle(KOKLinkButtonStyle())
                    if needsAccessibility {
                        Button("去授权") { Permissions.grantAccessibility() }
                            .buttonStyle(KOKSubtleButtonStyle())
                    }
                    Spacer()
                    Button("复制") { [weak self] in
                        guard KOKClipboard.copy(text) else { return }
                        KOKAccessibility.announce("已复制")
                        self?.hideWindow()
                    }.buttonStyle(KOKPrimaryButtonStyle(height: 28))
                }
            }
            .padding(18)
            .foregroundStyle(KOKColor.ink)
            .background(KOKChatPanelBackground(cornerRadius: KOKRadius.window))
            .overlay(RoundedRectangle(cornerRadius: KOKRadius.window).strokeBorder(KOKColor.hairline))
        )
        showWindow()
    }

    override func hideWindow() {
        super.hideWindow()
        panel?.contentView = nil
    }
}
