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
                Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    Text(text).font(.body).lineSpacing(4).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("关闭") { [weak self] in self?.hideWindow() }
                    if needsAccessibility {
                        Button("去授权") { Permissions.grantAccessibility() }
                    }
                    Spacer()
                    Button("复制") { [weak self] in
                        NSPasteboard.general.clearContents()
                        if NSPasteboard.general.setString(text, forType: .string) { self?.hideWindow() }
                    }.buttonStyle(KOKPrimaryButtonStyle(height: 28))
                }
            }
            .padding(18).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        )
        showWindow()
    }

    override func hideWindow() {
        super.hideWindow()
        panel?.contentView = nil
    }
}
