import SwiftUI

/// Only the active action is shown; shortcut labels come from the live settings.
struct PanelStartView: View {
    @AppStorage("voice_chat_auto_send") private var autoSend = true
    let needsService: Bool
    let asking: Bool
    let shortcut: String
    let openSettings: () -> Void

    private var copy: PanelStartCopy {
        PanelStartCopy.make(needsService: needsService, asking: asking, autoSend: autoSend)
    }

    var body: some View {
        let content = copy
        VStack(spacing: 0) {
            if needsService {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 25, weight: .regular))
                        .foregroundStyle(KOKColor.warning)
                        .accessibilityHidden(true)
                    Text(content.title)
                        .font(KOKType.title)
                        .foregroundStyle(KOKColor.ink)
                        .accessibilityAddTraits(.isHeader)
                    if let instruction = content.instruction {
                        Text(instruction)
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let actionTitle = content.actionTitle {
                        Button(actionTitle) { openSettings() }
                            .buttonStyle(KOKPrimaryButtonStyle(height: 30))
                            .padding(.top, 2)
                            .accessibilityHint("打开服务设置")
                    }
                }
                .padding(.horizontal, 28)
            } else {
                VStack(spacing: 10) {
                    Text(content.title)
                        .font(KOKType.title)
                        .foregroundStyle(KOKColor.ink)
                        .accessibilityAddTraits(.isHeader)
                    KOKShortcutKeys(shortcut: shortcut)
                    if content.instruction != nil || content.privacyNote != nil {
                        VStack(spacing: 6) {
                            if let instruction = content.instruction {
                                Text(instruction)
                                    .font(KOKType.caption)
                                    .foregroundStyle(KOKColor.inkSecondary)
                            }
                            if let privacyNote = content.privacyNote {
                                Text(privacyNote)
                                    .font(KOKType.caption)
                                    .foregroundStyle(KOKColor.inkMuted)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, 24)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct PanelStartCopy: Equatable {
    let title: String
    let instruction: String?
    let privacyNote: String?
    let actionTitle: String?

    static func make(needsService: Bool, asking: Bool, autoSend: Bool = true) -> PanelStartCopy {
        if needsService {
            return PanelStartCopy(
                title: "还没有可用的服务",
                instruction: "添加或启用一个服务，再回来试一次。",
                privacyNote: nil,
                actionTitle: "选择服务"
            )
        }
        if asking {
            return PanelStartCopy(
                title: "输入问题，或按住说话",
                instruction: "打字后按回车发送。按住快捷键说话会带上选中文字，" + (autoSend ? "松开自动发送。" : "松开后可先核对再发送。"),
                privacyNote: "首次用到时才请求所需权限。语音交给所选识别服务，发送的文字交给当前对话服务。",
                actionTitle: nil
            )
        }
        return PanelStartCopy(
            title: "翻译选中文字",
            instruction: "选中后按快捷键。",
            privacyNote: "首次用到时才请求「辅助功能」权限，可先跳过；选中的文字交给当前翻译服务。",
            actionTitle: nil
        )
    }
}
