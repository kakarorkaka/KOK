import SwiftUI

/// 首次提问时，面板的阅读区属于即将发送的材料。后续追问保留较小的附件条。
struct QuestionContextView: View {
    let context: SelectionProvider.Capture
    let preview: (ImageAttachment) -> Void
    let removeImage: () -> Void
    let removeText: () -> Void
    let removeAll: () -> Void

    var body: some View {
        GeometryReader { bounds in
            let combined = context.image != nil && context.text != nil
            let compact = combined && bounds.size.height < 250
            let available = max(0, bounds.size.height - (combined && !compact ? 34 : 0))
            ScrollView {
                VStack(spacing: 8) {
                    if combined && !compact {
                        HStack {
                            Text("本次提问").font(KOKType.control)
                            Spacer()
                            Button("全部移除", action: removeAll)
                                .buttonStyle(KOKLinkButtonStyle())
                        }
                        .padding(.horizontal, 4)
                        .frame(height: 26)
                    }
                    if let image = context.image {
                        imageCard(image, height: max(48, available * (combined ? 0.52 : 1) - 52))
                    }
                    if let text = context.text {
                        textCard(text)
                    }
                }
                .frame(minHeight: bounds.size.height, alignment: combined ? .top : .center)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .foregroundStyle(KOKColor.ink)
        .kokAnimation(KOKMotion.state, value: context.image != nil)
        .kokAnimation(KOKMotion.state, value: context.text != nil)
    }

    private func imageCard(_ image: ImageAttachment, height: CGFloat) -> some View {
        VStack(spacing: 4) {
            header(icon: "photo", title: context.text == nil ? context.label ?? "图片" : "图片",
                   detail: "\(image.dimensionText) · \(image.sizeText)",
                   removeTitle: "移除图片", remove: removeImage)
            Button { preview(image) } label: {
                AttachmentThumbnail(image: image, maxSide: .infinity, showsBorder: false)
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                    .contentShape(Rectangle())
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 24, height: 24)
                            .background(KOKColor.surface.opacity(0.94), in: Circle())
                            .overlay(Circle().stroke(KOKColor.hairline))
                            .padding(6)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("预览图片")
            .help("点击查看大图")
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .background(card)
    }

    private func textCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header(icon: "text.quote", title: context.image == nil ? context.label ?? "选中文字" : "选中文字",
                   detail: "\(text.count) 字" + (context.truncated ? " · 已截断" : ""),
                   removeTitle: "移除选中文字", remove: removeText)
            QuestionTextPreview(text: text)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
        .background(card)
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: KOKRadius.control, style: .continuous)
            .fill(KOKColor.surface)
            .strokeBorder(KOKColor.hairline)
    }

    private func header(icon: String, title: String, detail: String, removeTitle: String,
                        remove: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(title).font(KOKType.control).foregroundStyle(KOKColor.ink)
            Text(detail).layoutPriority(1)
            Spacer(minLength: 0)
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(IconButtonStyle())
            .accessibilityLabel(removeTitle)
            .help(removeTitle)
        }
        .font(KOKType.caption)
        .lineLimit(1)
        .foregroundStyle(KOKColor.inkSecondary)
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(height: 36)
    }
}

/// 连续上万字的单个 Text 在初次排版时会阻塞输入。仅渲染视口内的小段，发送内容保持原样。
private struct QuestionTextPreview: View {
    let text: String

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(Array(QuestionTextChunks.split(text).enumerated()), id: \.offset) { _, part in
                Text(verbatim: part)
                    .font(KOKType.body)
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

enum QuestionTextChunks {
    static func split(_ text: String) -> [String] {
        var remaining = text[...]
        var result: [String] = []
        while !remaining.isEmpty {
            let portion = remaining.prefix(480)
            if portion.endIndex == remaining.endIndex {
                result.append(String(remaining))
                break
            }
            let end = portion.lastIndex(where: { $0.isNewline }) ?? portion.endIndex
            result.append(String(remaining[..<end]))
            remaining = remaining[(end == portion.endIndex ? end : remaining.index(after: end))...]
        }
        return result
    }
}
