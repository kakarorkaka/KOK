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

    var body: some View {
        HStack(spacing: 8) {
            Button {
                startRecording()
            } label: {
                if isRecording {
                    Text("请按快捷键…")
                        .font(KOKType.caption)
                        .foregroundStyle(KOKAccent.strong)
                } else {
                    KOKShortcutKeys(shortcut: shortcuts.shortcut.displayString)
                }
            }
            .buttonStyle(KOKSubtleButtonStyle())
            .background(
                VoiceKeyMonitor(isRecording: $isRecording) { captured in
                    commit(captured)
                }
            )
            .help("点击后直接按新的快捷键；也可以直接按 Fn")
            .accessibilityLabel(
                isRecording
                    ? "请按新的语音输入快捷键"
                    : "当前语音输入快捷键 \(shortcuts.shortcut.displayString)，点击重新录制"
            )

            if isRecording {
                Button("取消") { cancelRecording() }
                    .buttonStyle(KOKSubtleButtonStyle())
            } else if shortcuts.shortcut.isEnabled {
                Button("停用") {
                    _ = shortcuts.update(.none)
                    notice = "已停用语音输入"
                }
                .buttonStyle(KOKLinkButtonStyle())
                .font(KOKType.caption)
                .help("停用语音输入快捷键，之后可以重新设置")
                .accessibilityLabel("停用语音输入")
            }

            if let notice {
                Text(notice)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .lineLimit(2)
                    .font(KOKType.caption)
                    .fixedSize()
            }
        }
        .onChange(of: isRecording) { _, recording in
            if recording {
                shortcuts.suspendTrigger()
            } else {
                shortcuts.resumeTrigger()
            }
        }
        .task(id: isRecording) {
            guard isRecording else { return }
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, isRecording else { return }
            isRecording = false
            notice = "没有录到快捷键，已保留原来的设置"
        }
        .onDisappear {
            if isRecording {
                isRecording = false
                shortcuts.resumeTrigger()
            }
        }
    }

    private func startRecording() {
        guard !isRecording else { return }
        notice = nil
        isRecording = true
    }

    private func cancelRecording() {
        isRecording = false
        notice = nil
    }

    private func commit(_ captured: VoiceInputShortcut) {
        let result = shortcuts.update(captured)
        DispatchQueue.main.async {
            switch result {
            case .applied(let swappedWith):
                if let swappedWith {
                    notice = "已与「\(swappedWith.title)」交换"
                } else {
                    notice = captured == .functionKey ? "已改为 Fn" : "已更新"
                }
            case .conflict(let other):
                notice = "\(captured.displayString) 已用于「\(other.title)」，请先改它"
            }
            isRecording = false
        }
    }
}

private struct VoiceKeyMonitor: NSViewRepresentable {
    @Binding var isRecording: Bool
    let onCapture: (VoiceInputShortcut) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            view.window?.makeFirstResponder(view)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let monitor = context.coordinator.monitor {
            NSEvent.removeMonitor(monitor)
            context.coordinator.monitor = nil
        }
        context.coordinator.fnWasDown = false
        guard isRecording else { return }

        nsView.window?.makeFirstResponder(nsView)
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged]
        ) { event in
            if event.type == .flagsChanged {
                let fnDown = event.modifierFlags.contains(.function)
                let justPressed = fnDown && !context.coordinator.fnWasDown
                context.coordinator.fnWasDown = fnDown
                let primary = event.modifierFlags.intersection([.shift, .control, .option, .command])
                if justPressed, primary.isEmpty {
                    DispatchQueue.main.async { onCapture(.functionKey) }
                    return nil
                }
                return event
            }

            if event.keyCode == 53 {
                DispatchQueue.main.async { isRecording = false }
                return nil
            }

            let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
            guard !modifiers.isEmpty,
                  let key = Key(carbonKeyCode: UInt32(event.keyCode)) else {
                return event
            }
            DispatchQueue.main.async { onCapture(.hotKey(key, modifiers)) }
            return nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var monitor: Any?
        var fnWasDown = false
    }
}
