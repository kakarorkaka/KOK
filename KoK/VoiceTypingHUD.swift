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
    /// 转写变长时把内容高度报给面板，窗口跟着长高，避免只显示三行。
    var onHeightChange: ((CGFloat) -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        case .done: return KOKColor.success
        case .failed, .requestingPermission, .preparing: return KOKColor.warning
        case .listening: return KOKColor.recording
        default: return KOKColor.recording
        }
    }

    private var primaryText: String {
        switch model.phase {
        case .idle:
            return ""
        case .requestingPermission:
            return VoiceInputService.requiresSpeechPermission
                ? "请在系统弹窗中允许麦克风与语音识别"
                : "请在系统弹窗中允许麦克风"
        case .preparing:
            return "正在准备语音识别…"
        case .listening:
            return voice.transcript.isEmpty ? "现在说，结束后落到当前光标" : visibleTranscript
        case .transcribing:
            return voice.transcript.isEmpty ? "正在转写…" : visibleTranscript
        case .polishing:
            return voice.transcript.isEmpty ? "正在整理成书面文字…" : visibleTranscript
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
        case .transcribing, .polishing:
            return model.finishHint.isEmpty ? "完成后会自动继续" : model.finishHint
        case .inserting:
            return "正在写入当前光标"
        case .done:
            return "⌘Z 可在原 App 里撤销"
        case .failed:
            return model.finishHint.isEmpty ? "再按 Fn 再试一次" : model.finishHint
        case .idle:
            return ""
        }
    }

    /// 只为 HUD 预览限长，保留最新的一段；实际插入的仍是完整转写。
    private var visibleTranscript: String {
        let text = voice.transcript
        guard text.count > 220 else { return text }
        return "…" + String(text.suffix(220))
    }

    @ViewBuilder
    private var statusIndicator: some View {
        if model.phase == .listening {
            Circle()
                .fill(KOKColor.recording)
                .frame(width: 6, height: 6)
                .shadow(color: KOKColor.recording.opacity(0.35), radius: 3)
                .transition(.opacity)
        } else {
            Image(systemName: iconName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(iconColor)
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .transition(.opacity)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                statusIndicator
                Text(model.phase.title)
                    .font(KOKType.label.weight(.semibold))
                    .foregroundStyle(KOKColor.inkSecondary)
                    .contentTransition(.opacity)

                Spacer(minLength: 8)

                if !model.targetAppName.isEmpty {
                    Text("→ \(model.targetAppName)")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(KOKColor.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            KOKColor.surfaceSubtle.opacity(0.85),
                            in: RoundedRectangle(cornerRadius: KOKRadius.keycap, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: KOKRadius.keycap, style: .continuous)
                                .stroke(KOKColor.hairline, lineWidth: 1)
                        )
                        .contentTransition(.opacity)
                }
            }

            HStack(alignment: .top, spacing: 9) {
                if model.phase == .listening {
                    KOKWaveform(
                        level: voice.audioLevel,
                        bars: 5,
                        barWidth: 3,
                        maxHeight: 26,
                        spacing: 2,
                        color: KOKColor.recording
                    )
                }

                Text(primaryText)
                    .font(KOKType.hud)
                    .lineSpacing(3)
                    .foregroundStyle(model.phase == .listening && voice.transcript.isEmpty ? KOKColor.inkSecondary : KOKColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(14)
                    .contentTransition(.opacity)
            }

            Spacer(minLength: 0)

            Text(hintText)
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.inkSecondary)
                .lineLimit(1)
                .contentTransition(.opacity)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 11)
        .frame(width: 380)
        .frame(minHeight: 140, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            RoundedRectangle(cornerRadius: KOKRadius.window, style: .continuous)
                .fill(.ultraThinMaterial)
        }
        .clipShape(RoundedRectangle(cornerRadius: KOKRadius.window, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: KOKRadius.window, style: .continuous)
                .stroke(KOKColor.hairline, lineWidth: 1)
        )
        .shadow(color: KOKColor.windowShadow, radius: 18, y: 8)
        .accessibilityElement(children: .combine)
        .kokAnimation(KOKMotion.state, value: model.phase)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { _, height in
            onHeightChange?(height)
        }
    }
}

// MARK: - 不抢焦点的 HUD 窗口

@MainActor
final class VoiceTypingHUDController {
    private let panel: NSPanel
    private var hideTask: Task<Void, Never>?
    private var screenVisibleFrame: NSRect?

    init(model: VoiceTypingHUDModel, voice: VoiceInputService) {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 140),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        self.panel = panel
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(
            rootView: VoiceTypingHUDView(model: model, voice: voice) { [weak self] height in
                DispatchQueue.main.async {
                    self?.applyContentHeight(height)
                }
            }
        )
    }

    func show() {
        hideTask?.cancel()
        hideTask = nil

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        if let visibleFrame = screen?.visibleFrame {
            screenVisibleFrame = visibleFrame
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

    /// HUD 高度随转写内容变化：
    /// 通常保持上沿不动向下长；撞到屏幕底部就整体上移，极端长文本时优先保住底部最新内容。
    private func applyContentHeight(_ height: CGFloat) {
        let limit = screenVisibleFrame.map { max(140, $0.height - 8) } ?? .greatestFiniteMagnitude
        let newHeight = min(max(140, height), limit)
        guard abs(panel.frame.height - newHeight) > 0.5 else { return }

        var frame = panel.frame
        let top = frame.maxY
        frame.size.height = newHeight
        frame.origin.y = top - newHeight

        if let visible = screenVisibleFrame {
            if newHeight <= visible.height {
                if frame.minY < visible.minY { frame.origin.y = visible.minY }
                if frame.maxY > visible.maxY { frame.origin.y = visible.maxY - newHeight }
            } else {
                frame.origin.y = visible.minY
            }
            if frame.maxX > visible.maxX { frame.origin.x = visible.maxX - frame.width }
            if frame.minX < visible.minX { frame.origin.x = visible.minX }
        }

        if panel.isVisible {
            KOKWindowMotion.setFrame(of: panel, to: frame)
        } else {
            panel.setFrame(frame, display: true)
        }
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
