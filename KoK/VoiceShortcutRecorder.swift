//
//  VoiceShortcutRecorder.swift
//  KoK
//
//  语音输入快捷键的录制器：默认 Fn 也能录，普通组合键直接录。
//

import SwiftUI
import HotKey

struct VoiceShortcutRecorder: View {
    @ObservedObject private var shortcuts = VoiceShortcutManager.shared
    @State private var isRecording = false
    @State private var notice: String?
    @FocusState private var recorderFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Button {
                startRecording()
            } label: {
                KOKShortcutRecorderLabel(
                    shortcut: shortcuts.shortcut.displayString,
                    isRecording: isRecording,
                    recordingTitle: "请按快捷键…"
                )
            }
            .buttonStyle(KOKShortcutRecorderButtonStyle(isRecording: isRecording, isFocused: recorderFocused))
            .focusEffectDisabled()
            .focused($recorderFocused)
            .help("点击后直接按新的快捷键；也可以直接按 Fn")
            .accessibilityLabel(
                isRecording
                    ? "请按新的语音输入快捷键"
                    : "当前语音输入快捷键 \(shortcuts.shortcut.displayString)，点击重新录制"
            )

            if isRecording {
                Button("取消") { cancelRecording() }
                    .buttonStyle(KOKLinkButtonStyle())
            }
            // 这一行只负责录键，和其它四个动作的快捷键行保持一致；
            // 启用 / 停用语音输入在「偏好」里用开关控制。

            if let message = notice ?? shortcuts.shortcutIssue {
                Text(message)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .lineLimit(2)
                    .font(KOKType.caption)
                    .fixedSize()
            }
        }
        .onDisappear { cancelRecording() }
    }

    private func startRecording() {
        guard !isRecording, let window = NSApp.keyWindow else { return }
        notice = nil
        ShortcutRecordingSession.shared.start(window: window, action: nil, onEnd: {
            isRecording = false
        }, onCapture: commit)
        isRecording = true
    }

    private func cancelRecording() {
        if isRecording { ShortcutRecordingSession.shared.cancel() }
    }

    private func commit(_ captured: VoiceInputShortcut) {
        switch shortcuts.update(captured) {
        case .rejected(let issue): notice = issue
        case .applied(let swappedWith):
            if let swappedWith {
                notice = "已与「\(swappedWith.title)」交换"
            } else {
                notice = captured == .functionKey ? "已改为 Fn" : "已更新"
            }
        case .conflict(let other):
            notice = "\(captured.displayString) 已用于「\(other.title)」，请先改它"
        }
    }
}
