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
            actions(compact: false)
            actions(compact: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actions(compact: Bool) -> some View {
        HStack(spacing: compact ? 4 : 9) {
            if isCurrent, message.transformState == nil, message.canCopyContent {
                Button(action: onAskFollowUp) {
                    Label("追问", systemImage: "bubble.left").frame(height: 26)
                }
                .help("带着原文和译文继续提问，也可以直接打字")
                .accessibilityLabel("继续提问")
            }
            if message.transformState != .failed, !message.content.isEmpty {
                Button(action: onSpeak) {
                    Image(systemName: isSpeaking ? "stop.fill" : "speaker.wave.2").frame(width: 26, height: 26)
                }
                .foregroundStyle(isSpeaking ? KOKAccent.strong : KOKColor.inkSecondary)
                .help(isSpeaking ? "停止朗读" : "朗读译文")
                .accessibilityLabel(isSpeaking ? "停止朗读" : "朗读译文")
            }
            if showRetry {
                Button(action: onRetranslate) {
                    Image(systemName: "arrow.clockwise").frame(width: 26, height: 26)
                }
                .help(isCurrent ? "重译（⌘R）" : "重译这段原文")
                .accessibilityLabel("重译")
            }
            Spacer(minLength: 4)
            if message.canCopyContent {
                Button(action: onCopy) {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 15)
                        // 反馈不改变按钮宽度，避免相邻的替换按钮移动。
                        Text("已复制").hidden().overlay { Text(copied ? "已复制" : "复制") }
                    }.frame(height: 26)
                }
                .foregroundStyle(copied ? KOKColor.success : KOKColor.inkSecondary)
                .help(isCurrent ? "复制译文（⌘C）" : "复制译文")
                .accessibilityLabel(copied ? "已复制" : "复制译文")
            }
            if offersReplacement {
                Button(action: onReplace) {
                    HStack(spacing: 5) {
                        Text("替换原处")
                        if !compact { Text("⌘↩").foregroundStyle(.secondary) }
                    }
                }
                .buttonStyle(KOKTonalButtonStyle())
                .help("替换原处（⌘↩）")
                .accessibilityLabel("替换原处")
            }
        }
        .buttonStyle(IconButtonStyle())
        .font(KOKType.label)
        .foregroundStyle(KOKColor.inkSecondary)
        .lineLimit(1)
    }
}
