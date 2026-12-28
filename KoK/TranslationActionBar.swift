import SwiftUI

struct TranslationActionBar: View {
    let message: ChatMessage
    let isCurrent: Bool
    let copied: Bool
    let isSpeaking: Bool
    let showRetry: Bool
    let onReplace: () -> Void
    let onCopy: () -> Void
    let onRetranslate: () -> Void
    let onSpeak: () -> Void
    let onAskFollowUp: () -> Void

    var offersReplacement: Bool { isCurrent && message.canReplaceSource }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            actions(showShortcut: true)
            actions(showShortcut: false).labelStyle(.titleOnly)
            actions(showShortcut: false).labelStyle(.iconOnly)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // 复制前后预留同一宽度；即使显示「已复制」也不重新选择布局。
    private var copyTitle: some View {
        Text("已复制").hidden().overlay { Text(copied ? "已复制" : "复制") }
    }

    private func actions(showShortcut: Bool) -> some View {
        HStack(spacing: showShortcut ? 8 : 5) {
            if offersReplacement {
                Button(action: onReplace) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10, weight: .semibold))
                        Text("替换原处")
                        if showShortcut { KOKKeyCap(text: "⌘↩") }
                    }
                }
                .buttonStyle(KOKPrimaryButtonStyle(height: 26))
                .help("替换原处（⌘↩）")
                .accessibilityLabel("替换原处")
            }
            if message.canCopyContent {
                if offersReplacement {
                    Button(action: onCopy) {
                        Label {
                            copyTitle
                        } icon: {
                            copyIcon
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                    }
                    .foregroundStyle(copied ? KOKColor.success : KOKColor.inkSecondary)
                    .help("复制译文（⌘C）")
                    .accessibilityLabel(copied ? "已复制" : "复制译文")
                } else {
                    Button(action: onCopy) {
                        HStack(spacing: 4) {
                            copyIcon
                            copyTitle
                            if showShortcut, isCurrent { KOKKeyCap(text: "⌘C") }
                        }
                    }
                    .buttonStyle(KOKPrimaryButtonStyle(height: 26))
                    .help(isCurrent ? "复制译文（⌘C）" : "复制译文")
                    .accessibilityLabel(copied ? "已复制" : "复制译文")
                }
            }
            if showRetry {
                Button(action: onRetranslate) {
                    Label("重译", systemImage: "arrow.clockwise")
                        .padding(.horizontal, 4).padding(.vertical, 2)
                }
                .help(isCurrent ? "重译（⌘R）" : "重译这段原文")
            }
            if message.transformState != .failed, !message.content.isEmpty {
                Button(action: onSpeak) {
                    Label(isSpeaking ? "停止" : "朗读", systemImage: isSpeaking ? "stop.fill" : "speaker.wave.2")
                        .padding(.horizontal, 4).padding(.vertical, 2)
                }
                .foregroundStyle(isSpeaking ? KOKAccent.strong : KOKColor.inkSecondary)
                .help(isSpeaking ? "停止朗读" : "朗读译文")
                .accessibilityLabel(isSpeaking ? "停止朗读" : "朗读译文")
            }
            if isCurrent, message.transformState == nil, message.canCopyContent {
                Button(action: onAskFollowUp) {
                    Label("继续问", systemImage: "bubble.left.and.text.bubble.right")
                        .padding(.horizontal, 4).padding(.vertical, 2)
                }
                .help("带着原文和译文继续提问，也可以直接打字")
                .accessibilityLabel("继续提问")
            }
        }
        .buttonStyle(IconButtonStyle())
        .font(KOKType.caption)
        .foregroundStyle(KOKColor.inkSecondary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var copyIcon: some View {
        Image(systemName: copied ? "checkmark" : "doc.on.doc")
            .font(.system(size: 11, weight: .medium))
            .frame(width: 14)
    }
}
