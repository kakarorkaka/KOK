import Foundation
import SwiftUI

/// Only the active action is shown; shortcut labels come from the live settings.
struct PanelStartView: View {
    @AppStorage("voice_chat_auto_send") private var autoSend = true
    let needsService: Bool
    let asking: Bool
    let shortcut: String
    let openSettings: () -> Void
    /// 捕获未成功时的中性提示。非空时替换通用操作说明与隐私说明，避免重复提示。
    var hint: String? = nil
    /// 用户明确点击「粘贴并翻译」；nil 时不提供这个入口。
    var onPaste: (() -> Void)? = nil
    var onTranslate: ((String) -> Void)? = nil
    var focusRequest = 0
    @State private var source = ""
    @FocusState private var sourceFocused: Bool

    private var copy: PanelStartCopy {
        PanelStartCopy.displayed(needsService: needsService, asking: asking, autoSend: autoSend, hint: hint)
    }

    var body: some View {
        let content = copy
        let captureHint = hint?.trimmingCharacters(in: .whitespacesAndNewlines)
        let showsCaptureHint = !needsService && captureHint?.isEmpty == false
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
            } else if showsCaptureHint {
                // 中性提示：不显示权限引导，也不与通用说明重复；只给出用户可点的下一步。
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Text(content.title)
                            .font(KOKType.title)
                            .foregroundStyle(KOKColor.ink)
                            .accessibilityAddTraits(.isHeader)
                        KOKShortcutKeys(shortcut: shortcut)
                    }
                    if let instruction = content.instruction {
                        Text(instruction)
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        if let onTranslate {
                            TextField("输入原文，回车翻译", text: $source)
                                .textFieldStyle(.plain).multilineTextAlignment(.leading)
                                .focused($sourceFocused)
                                .padding(.horizontal, 10).frame(height: 32)
                                .background(KOKColor.surface, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(sourceFocused ? KOKColor.borderStrong : KOKColor.hairline))
                                .onAppear { sourceFocused = true }
                                .onChange(of: focusRequest) { _, _ in sourceFocused = true }
                                .onSubmit { if !source.isEmpty { onTranslate(source) } }
                        }
                        if !source.isEmpty, let onTranslate {
                            Button("翻译") { onTranslate(source) }.buttonStyle(KOKPrimaryButtonStyle(height: 30))
                        } else if let onPaste {
                            Button("粘贴并翻译", action: onPaste)
                                .buttonStyle(KOKSubtleButtonStyle())
                                .help("读取剪贴板里的纯文字并发给当前翻译服务")
                        }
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
                privacyNote: "语音交给所选识别服务，发送的文字交给当前对话服务。",
                actionTitle: nil
            )
        }
        return PanelStartCopy(
            title: "翻译选中文字",
            instruction: "选中后按快捷键。",
            privacyNote: "选中的文字交给当前翻译服务。",
            actionTitle: nil
        )
    }

    /// 捕获未成功时，用一条中性提示替换通用操作说明与隐私说明：
    /// 既不重复「选中后按快捷键」，也不附带与本次失败无关的权限引导。
    static func displayed(
        needsService: Bool,
        asking: Bool,
        autoSend: Bool = true,
        hint: String?
    ) -> PanelStartCopy {
        let base = make(needsService: needsService, asking: asking, autoSend: autoSend)
        let trimmed = hint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !needsService, !trimmed.isEmpty else { return base }
        return PanelStartCopy(
            title: base.title,
            instruction: trimmed,
            privacyNote: nil,
            actionTitle: nil
        )
    }
}
