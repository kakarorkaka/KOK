//
//  VoiceTypingHUD.swift
//  KoK
//
//  语音输入（说话落字）的轻量 HUD。
//
//  和 ChatPanel 不同：这里不抢焦点、不打开输入框，只负责让用户知道
//  「在听 / 在整理 / 已经插入」。窗口是 nonactivating panel，
//  说完后文字直接落到原来的光标里。
//

import AppKit
import Combine
import SwiftUI

// MARK: - 状态

enum VoiceTypingPhase: Equatable {
    case idle
    case requestingPermission
    case preparing
    case listening
    case transcribing
    case polishing
    case inserting
    case done
    case failed

    var title: String {
        switch self {
        case .idle: return ""
        case .requestingPermission: return "等待授权"
        case .preparing: return "准备中"
        case .listening: return "正在听"
        case .transcribing: return "正在转写"
        case .polishing: return "正在整理"
        case .inserting: return "正在插入"
        case .done: return "已插入"
        case .failed: return "未完成"
        }
    }
}

@MainActor
final class VoiceTypingHUDModel: ObservableObject {
    @Published var phase: VoiceTypingPhase = .idle
    @Published var message = ""
    @Published var targetAppName = ""
    @Published var finishHint = ""
}

// MARK: - HUD

struct VoiceTypingHUDView: View {
    @ObservedObject var model: VoiceTypingHUDModel
    @ObservedObject var voice: VoiceInputService

    private var iconName: String {
        switch model.phase {
        case .requestingPermission: return "bell.badge"
        case .preparing: return "hourglass"
        case .listening: return "waveform"
        case .transcribing: return "text.viewfinder"
        case .polishing: return "sparkles"
        case .inserting: return "arrow.down.to.line"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .idle: return "waveform"
        }
    }

    private var iconColor: Color {
        switch model.phase {
        case .done: return .green
        case .failed, .requestingPermission, .preparing: return .orange
        default: return .red
        }
    }

    private var primaryText: String {
        switch model.phase {
        case .idle:
            return ""
        case .requestingPermission:
            return "请在系统弹窗中允许麦克风与语音识别"
        case .preparing:
            return "正在准备语音识别…"
        case .listening:
            return voice.transcript.isEmpty ? "说吧，说完会落入当前光标" : voice.transcript
        case .transcribing:
            return voice.transcript.isEmpty ? "正在转写…" : voice.transcript
        case .polishing:
            return voice.transcript.isEmpty ? "正在整理成书面文字…" : voice.transcript
        case .inserting:
            return "正在插入当前光标…"
        case .done:
            return "文字已插入当前光标"
        case .failed:
            return model.message.isEmpty ? "没听出内容，再按住说一次" : model.message
        }
    }

    private var hintText: String {
        switch model.phase {
        case .requestingPermission:
            return "授权完成后再开始"
        case .preparing:
            return "准备好后会自动开始听"
        case .listening:
            return model.finishHint.isEmpty ? "松开后落入当前光标" : model.finishHint
        case .transcribing, .polishing, .inserting:
            return "稍等一下"
        case .done:
            return "⌘Z 可在原 App 里撤销"
        case .failed:
            return "再说一次"
        case .idle:
            return ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: iconName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(iconColor)
                Text(model.phase.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)

                Spacer(minLength: 8)

                if !model.targetAppName.isEmpty {
                    Text("→ \(model.targetAppName)")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            HStack(alignment: .top, spacing: 8) {
                if model.phase == .listening {
                    VoiceTypingWaveform(level: voice.audioLevel)
                        .padding(.top, 2)
                }

                Text(primaryText)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(model.phase == .listening && voice.transcript.isEmpty ? .secondary : .primary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text(hintText)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .lineLimit(1)

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: 380, height: 140, alignment: .topLeading)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
    }
}

private struct VoiceTypingWaveform: View {
    let level: CGFloat

    private let weights: [CGFloat] = [0.42, 0.76, 1.0, 0.72, 0.4]

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<weights.count, id: \.self) { index in
                Capsule()
                    .fill(Color.red.opacity(0.85))
                    .frame(width: 3, height: max(4, 24 * weights[index] * max(0.18, min(1, level))))
                    .animation(.easeOut(duration: 0.1), value: level)
            }
        }
        .frame(width: 27, height: 24)
    }
}

// MARK: - 不抢焦点的 HUD 窗口

@MainActor
final class VoiceTypingHUDController {
    private let panel: NSPanel
    private var hideTask: Task<Void, Never>?

    init(model: VoiceTypingHUDModel, voice: VoiceInputService) {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 140),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: VoiceTypingHUDView(model: model, voice: voice))
        self.panel = panel
    }

    func show() {
        hideTask?.cancel()
        hideTask = nil

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        if let visibleFrame = screen?.visibleFrame {
            var origin = NSPoint(
                x: mouse.x + 14,
                y: mouse.y - panel.frame.height - 14
            )
            if origin.x + panel.frame.width > visibleFrame.maxX {
                origin.x = mouse.x - panel.frame.width - 14
            }
            if origin.x < visibleFrame.minX {
                origin.x = visibleFrame.minX + 4
            }
            if origin.y < visibleFrame.minY {
                origin.y = mouse.y + 14
            }
            if origin.y + panel.frame.height > visibleFrame.maxY {
                origin.y = visibleFrame.maxY - panel.frame.height
            }
            panel.setFrameOrigin(origin)
        }

        // 用 orderFrontRegardless 而不是 makeKeyAndOrderFront：HUD 不能抢走目标 App 的键盘焦点。
        panel.orderFrontRegardless()
    }

    func hide(after seconds: TimeInterval? = nil) {
        hideTask?.cancel()
        hideTask = nil

        guard let seconds else {
            panel.orderOut(nil)
            return
        }

        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.panel.orderOut(nil)
        }
    }
}
