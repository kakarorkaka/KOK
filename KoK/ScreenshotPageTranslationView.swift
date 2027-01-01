//
//  ScreenshotPageTranslationView.swift
//  KoK
//
//  截图整页翻译结果：可滚动查看原文和译文，分别复制。
//

import AppKit
import SwiftUI

struct ScreenshotPageTranslationView: View {
    @ObservedObject var model: ScreenshotPageTranslationModel
    let onClose: () -> Void

    private enum CopyTarget: Equatable {
        case translation
        case source
    }

    @State private var copied: CopyTarget?
    @State private var copiedResetTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            header

            Rectangle()
                .fill(KOKColor.hairline)
                .frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch model.phase {
                    case .idle, .recognizing:
                        loadingView
                    case .failed(let message):
                        errorView(message)
                        // 即使后续某段翻译失败，已完成的 OCR 和局部结果仍可取用。
                        if !model.translatedText.isEmpty { translatedSection }
                        if !model.sourceText.isEmpty { sourceSection }
                    case .translating, .done:
                        resultView
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 520, minHeight: 380)
        .background(KOKColor.windowFallback)
        .onDisappear { copiedResetTask?.cancel() }
        .onChange(of: model.phase) { _, phase in
            if phase == .recognizing {
                copiedResetTask?.cancel()
                copied = nil
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                Circle()
                    .fill(KOKAccent.base.opacity(0.12))
                    .frame(width: 36, height: 36)
                Image(systemName: "character.bubble")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(KOKAccent.strong)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("截图翻译")
                    .font(KOKType.title)
                    .foregroundStyle(KOKColor.ink)
                Text(subtitle)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 12)

            if case .translating(let current, let total) = model.phase {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("第 \(current) / \(total) 段")
                        .font(KOKType.caption.monospacedDigit())
                        .foregroundStyle(KOKColor.inkSecondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("正在翻译第 \(current) 段，共 \(total) 段")
            }
            Button("关闭") {
                onClose()
            }
            .buttonStyle(KOKSubtleButtonStyle())
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    private var subtitle: String {
        if model.targetLanguage.isEmpty {
            return "识别截图里的文字，并按当前翻译方向翻译"
        }
        if model.engineName.isEmpty {
            return "译为 \(model.targetLanguage)"
        }
        return "\(model.engineName) · 译为 \(model.targetLanguage)"
    }

    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
            Text("正在识别截图文字…")
                .font(KOKType.body)
                .foregroundStyle(KOKColor.inkSecondary)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    private func errorView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("翻译失败")
            SettingsCard {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(KOKColor.warning)
                    Text(message)
                        .font(KOKType.body)
                        .foregroundStyle(KOKColor.inkSecondary)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                    Button("重试") {
                        model.retry()
                    }
                    .buttonStyle(KOKSubtleButtonStyle())
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 22)
                .padding(.vertical, 26)
            }
        }
    }

    private var resultView: some View {
        VStack(alignment: .leading, spacing: 0) {
            translatedSection
            sourceSection
        }
    }

    private var partial: Bool {
        if case .failed = model.phase { return true }
        return false
    }

    private var translatedSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader(
                partial ? "部分译文" : "译文",
                hint: partial ? "翻译中断，内容不完整" : translationHint,
                actionTitle: copied == .translation ? "已复制" : (partial ? "复制部分译文" : "复制"),
                actionDisabled: model.translatedText.isEmpty || (model.phase != .done && !partial),
                action: { copy(model.translatedText, as: .translation) }
            )
            SettingsCard {
                Text(verbatim: model.translatedText.isEmpty
                     ? (model.phase == .done ? "没有译文" : "正在翻译…")
                     : model.translatedText)
                    .font(KOKType.body)
                    .foregroundStyle(model.translatedText.isEmpty ? KOKColor.inkSecondary : KOKColor.ink)
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
            }
        }
    }

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader(
                "原文（OCR）",
                hint: "\(model.sourceText.count) 字",
                actionTitle: copied == .source ? "已复制" : "复制",
                actionDisabled: model.sourceText.isEmpty,
                action: { copy(model.sourceText, as: .source) }
            )
            SettingsCard {
                Text(model.sourceText)
                    .font(KOKType.body)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
            }

            SettingsNote("OCR 在本机完成，识别出的文字会发送给当前翻译服务。")
            Button("用动作处理识别文字…") {
                ActionPanelController.shared.offer(model.sourceText, source: "截图识别")
            }
            .buttonStyle(KOKLinkButtonStyle()).disabled(model.sourceText.isEmpty)
            .padding(.top, 8)
        }
    }

    private var translationHint: String {
        if case .translating = model.phase {
            return "翻译中"
        }
        return model.targetLanguage
    }

    private func copy(_ text: String, as target: CopyTarget) {
        guard KOKClipboard.copy(text) else { return }
        // 按钮标题会变成「已复制」，但读屏不一定会读出来；补一条播报。
        KOKAccessibility.announce("已复制")

        copied = target
        copiedResetTask?.cancel()
        copiedResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            if copied == target {
                copied = nil
            }
        }
    }
}
