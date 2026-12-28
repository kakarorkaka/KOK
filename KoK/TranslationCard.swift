import SwiftUI

/// 翻译态与历史记录共用。只有本轮明确可编辑的来源能显示替换按钮。
struct TranslationCard: View {
    struct Failure {
        let detail: String
        let actionTitle: String?
        let recover: () -> Void
    }

    let message: ChatMessage
    let isStreaming: Bool
    let isCurrent: Bool
    let isSpeakingSource: Bool
    let isSpeakingResult: Bool
    let failure: Failure?
    let onCopy: () -> Void
    let copied: Bool
    let onReplace: () -> Void
    let onAskFollowUp: () -> Void
    let onRetranslate: () -> Void
    let onSpeakSource: () -> Void
    let onSpeakResult: () -> Void

    @State private var sourceExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let source = message.transformSource {
                sourceRow(source)
            }
            if message.transformState == nil && message.content.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在翻译…").font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
                }
            } else {
                if message.transformState != .failed {
                    Text(message.content)
                        .font(KOKType.body)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let failure {
                    recovery(failure)
                } else if let state = message.transformState {
                    Label(state == .failed ? "未取得译文" : state.title,
                          systemImage: state == .failed ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(KOKType.caption)
                        .foregroundStyle(state == .failed ? KOKColor.danger : KOKColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !isStreaming, failure == nil || message.canCopyContent {
                    TranslationActionBar(
                        message: message, isCurrent: isCurrent, copied: copied,
                        isSpeaking: isSpeakingResult, showRetry: failure == nil,
                        onReplace: onReplace, onCopy: onCopy, onRetranslate: onRetranslate,
                        onSpeak: onSpeakResult, onAskFollowUp: onAskFollowUp
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .kokCard(padding: 16)
    }

    private func sourceRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Text(text)
                .font(KOKType.caption)
                .lineSpacing(3)
                .foregroundStyle(KOKColor.inkSecondary)
                .lineLimit(sourceExpanded ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3)
                .accessibilityLabel("原文，\(text)")
            if text.contains("\n") || text.count > 20 {
                Button {
                    withAnimation(reduceMotion ? nil : KOKMotion.layout) { sourceExpanded.toggle() }
                } label: {
                    Image(systemName: sourceExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .help(sourceExpanded ? "收起原文" : "展开原文")
                .accessibilityLabel(sourceExpanded ? "收起原文" : "展开原文")
            }
            Button(action: onSpeakSource) {
                Image(systemName: isSpeakingSource ? "stop.fill" : "speaker.wave.2")
                    .font(.system(size: 10, weight: .medium))
                    .frame(width: 22, height: 22)
            }
            .foregroundStyle(isSpeakingSource ? KOKAccent.strong : KOKColor.inkSecondary)
            .help(isSpeakingSource ? "停止朗读原文" : "朗读原文")
            .accessibilityLabel(isSpeakingSource ? "停止朗读原文" : "朗读原文")
        }
        .buttonStyle(IconButtonStyle())
        .foregroundStyle(KOKColor.inkSecondary)
    }

    private func recovery(_ failure: Failure) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(failure.detail)
                .font(KOKType.body)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let title = failure.actionTitle {
                Button(title, action: failure.recover)
                    .buttonStyle(KOKPrimaryButtonStyle(height: 26))
            }
        }
    }
}
