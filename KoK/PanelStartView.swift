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
    @ObservedObject private var voice = VoiceShortcutManager.shared
    @State private var showingHelp = false
    @FocusState private var sourceFocused: Bool

    private var copy: PanelStartCopy {
        PanelStartCopy.displayed(needsService: needsService, asking: asking, autoSend: autoSend,
                                 hint: hint, smartFn: voice.smartFn, shortcutEnabled: !shortcut.isEmpty)
    }

    var body: some View {
        let content = copy
        let captureHint = hint?.trimmingCharacters(in: .whitespacesAndNewlines)
        let showsCaptureHint = !needsService && captureHint?.isEmpty == false
        GeometryReader { bounds in
            ScrollView {
                contentBody(content, showsCaptureHint: showsCaptureHint)
                    .frame(maxWidth: .infinity, minHeight: bounds.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .multilineTextAlignment(.center)
        }
    }

    private func contentBody(_ content: PanelStartCopy, showsCaptureHint: Bool) -> some View {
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
                        if !shortcut.isEmpty { KOKShortcutKeys(shortcut: shortcut) }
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
                                .onSubmit { if canTranslate { onTranslate(source) } }
                        }
                        if canTranslate, let onTranslate {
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
                VStack(spacing: 9) {
                    Image(systemName: asking ? "text.bubble" : "character.bubble")
                        .font(.system(size: 25, weight: .medium))
                        .foregroundStyle(KOKColor.inkSecondary)
                        .accessibilityHidden(true)
                    Text(content.title)
                        .font(KOKType.title)
                        .foregroundStyle(KOKColor.ink)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 6) {
                        if !shortcut.isEmpty {
                            KOKShortcutKeys(shortcut: shortcut)
                        }
                        Text(asking
                             ? (shortcut.isEmpty ? "点击「框选补图」或粘贴图片，回车发送" : "划词或指向图片后提问，也可以直接框选")
                             : (shortcut.isEmpty ? "在菜单栏中选择翻译" : "选中文字后按此键翻译"))
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkSecondary)
                    }
                    Button {
                        showingHelp.toggle()
                    } label: {
                        Label(asking ? "提问方式与数据使用" : "翻译与数据使用", systemImage: "info.circle")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkMuted)
                            .padding(4)
                    }
                    .buttonStyle(IconButtonStyle())
                    .popover(isPresented: $showingHelp) {
                        VStack(alignment: .leading, spacing: 8) {
                            if asking, let instruction = content.instruction { Text(instruction) }
                            if let privacyNote = content.privacyNote { Text(privacyNote) }
                        }
                        .font(KOKType.bubble)
                        .foregroundStyle(KOKColor.ink)
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(14)
                        .frame(width: 274)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private var canTranslate: Bool {
        !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct PanelStartCopy: Equatable {
    let title: String
    let instruction: String?
    let privacyNote: String?
    let actionTitle: String?

    static func make(needsService: Bool, asking: Bool, autoSend: Bool = true, smartFn: Bool = false, shortcutEnabled: Bool = true) -> PanelStartCopy {
        if needsService {
            return PanelStartCopy(
                title: "还没有可用的服务",
                instruction: "添加或启用一个服务，再回来试一次。",
                privacyNote: nil,
                actionTitle: "选择服务"
            )
        }
        if asking {
            let voice = smartFn ? "按住 Fn" : (shortcutEnabled ? "按住快捷键" : "点击麦克风")
            let title = smartFn ? "输入问题，或按住 Fn 说话" : (shortcutEnabled ? "输入问题，或按住说话" : "输入问题，或点击麦克风")
            let sending = autoSend ? "松开自动发送，悬停取图时先核对。" : "松开后可先核对再发送。"
            return PanelStartCopy(
                title: title,
                instruction: "选中文字、复制图片或点「框选补图」。拖动框选，松开后图片会回到提问框。打字按回车发送。\(voice)说话，" + (smartFn || shortcutEnabled ? sending : "结束后可核对内容。"),
                privacyNote: "语音交给所选识别服务，发送的文字交给当前对话服务，附图也会发送。",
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
        hint: String?,
        smartFn: Bool = false,
        shortcutEnabled: Bool = true
    ) -> PanelStartCopy {
        let base = make(needsService: needsService, asking: asking, autoSend: autoSend, smartFn: smartFn, shortcutEnabled: shortcutEnabled)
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
