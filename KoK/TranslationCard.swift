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
    @State private var sourceOverflows = false
    var standalone = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 对话里保留的历史翻译卡片：只收紧边距，操作项（含朗读）全部保留。
    private var isHistoryCard: Bool { !standalone && !isCurrent }

    var body: some View {
        VStack(alignment: .leading, spacing: isHistoryCard ? 8 : 10) {
            if let source = message.transformSource {
                sourceRow(source)
                Divider()
            }
            if message.transformState == nil && message.content.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在翻译…").font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
                }
            } else {
                if message.transformState != .failed {
                    Text(message.content)
                        .font(standalone ? KOKType.translation : KOKType.body)
                        .foregroundStyle(KOKColor.ink)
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
        .padding(standalone ? 6 : (isHistoryCard ? 12 : 16))
        .background {
            if !standalone {
                RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
                    .fill(KOKColor.surface)
            }
        }
        .overlay {
            if !standalone {
                RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
                    .stroke(KOKColor.hairline, lineWidth: 1)
            }
        }
    }

    @ViewBuilder
    private func sourceRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 4) {
            let original = Text(verbatim: text).font(KOKType.body).lineSpacing(3)
            original
                .foregroundStyle(KOKColor.inkSecondary)
                .lineLimit(sourceExpanded ? nil : TranslationPreviewLayout.lines)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    TranslationPreviewLayout {
                        original.lineLimit(TranslationPreviewLayout.lines)
                        original.lineLimit(TranslationPreviewLayout.lines + 1)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: Bool.self) { $0.size.height > 0.5 } action: { overflows in
                        sourceOverflows = overflows
                        if !overflows { sourceExpanded = false }
                    }
                    .hidden().accessibilityHidden(true)
                }
                .padding(.vertical, 3)
                .accessibilityLabel("原文，\(text)")
            Button(action: onSpeakSource) {
                Image(systemName: isSpeakingSource ? "stop.fill" : "speaker.wave.2")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 24, height: 24)
            }
            .foregroundStyle(isSpeakingSource ? KOKAccent.strong : KOKColor.inkSecondary)
            .help(isSpeakingSource ? "停止朗读原文" : "朗读原文")
            .accessibilityLabel(isSpeakingSource ? "停止朗读原文" : "朗读原文")
        }
        .buttonStyle(IconButtonStyle())
        .foregroundStyle(KOKColor.inkSecondary)
        if sourceOverflows {
            Button {
                withAnimation(reduceMotion ? nil : KOKMotion.layout) { sourceExpanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text(sourceExpanded ? "收起原文" : "展开原文").font(KOKType.label)
                    Image(systemName: sourceExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }.frame(minHeight: 22)
            }
            .buttonStyle(.plain).foregroundStyle(KOKAccent.strong)
            .help(sourceExpanded ? "收起原文" : "展开原文")
            .accessibilityLabel(sourceExpanded ? "收起原文" : "展开原文")
        }
    }

    private func recovery(_ failure: Failure) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(failure.detail)
                .font(KOKType.body)
                .foregroundStyle(KOKColor.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let title = failure.actionTitle {
                Button(title, action: failure.recover)
                    .buttonStyle(KOKPrimaryButtonStyle(height: 26))
            }
        }
    }
}

/// 仅比较三行与四行的实际高度。测量不占用正文宽度，也不依赖展开状态。
struct TranslationPreviewLayout: Layout {
    static let lines = 3

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let width = proposal.width, width.isFinite, subviews.count == 2 else { return .zero }
        let size = ProposedViewSize(width: width, height: nil)
        let delta = subviews[1].sizeThatFits(size).height - subviews[0].sizeThatFits(size).height
        return CGSize(width: width, height: max(0, delta))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil)) }
    }
}
