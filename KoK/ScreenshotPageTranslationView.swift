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
            SettingsSectionHeader(
                "译文",
                hint: translationHint,
                actionTitle: copied == .translation ? "已复制" : "复制",
                actionDisabled: model.translatedText.isEmpty || model.phase != .done,
                action: { copy(model.translatedText, as: .translation) }
            )
            SettingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    if case .translating = model.phase, !model.translatedText.isEmpty {
                        Text(model.translatedText)
                            .font(KOKType.body)
                            .foregroundStyle(KOKColor.ink)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if case .translating(let current, let total) = model.phase {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在翻译 \(current) / \(total) 段…")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkSecondary)
                        }
                    } else if model.phase == .done {
                        Text(model.translatedText.isEmpty ? "没有译文" : model.translatedText)
                            .font(KOKType.body)
                            .foregroundStyle(KOKColor.ink)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }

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

            SettingsNote("OCR 在本机完成；识别出的文字会发送给当前翻译引擎。")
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
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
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
