import SwiftUI

/// Only the active action is shown; shortcut labels come from the live settings.
struct PanelStartView: View {
    let needsService: Bool
    let asking: Bool
    let shortcut: String
    let openSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if needsService {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 25, weight: .regular))
                        .foregroundStyle(KOKColor.warning)
                        .accessibilityHidden(true)
                    Text("还没有可用的模型")
                        .font(KOKType.title)
                        .foregroundStyle(KOKColor.ink)
                    Text("在设置中选择可用的服务，或添加自己的服务商。")
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.inkSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("选择服务") { openSettings() }
                        .buttonStyle(KOKPrimaryButtonStyle(height: 30))
                        .padding(.top, 2)
                }
                .padding(.horizontal, 28)
            } else {
                VStack(spacing: 10) {
                    Text(asking ? "语音提问" : "选中文字后按下")
                        .font(KOKType.title)
                        .foregroundStyle(KOKColor.ink)
                    KOKShortcutKeys(shortcut: shortcut)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(shortcut))
                    if asking {
                        Text("按住快捷键说话，会带上选中的文字。")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 24)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
