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

enum VoiceTypingHUDMetrics {
    static let width: CGFloat = 380
    static let minHeight: CGFloat = 96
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
    @State private var lastAnnouncedPhase: VoiceTypingPhase = .idle

    private var interrupted: Bool {
        (model.phase == .listening || model.phase == .transcribing) && voice.errorMessage != nil
    }

    private var iconName: String {
        switch model.phase {
        case .requestingPermission: return "bell.badge"
        case .preparing: return "hourglass"
        case .listening: return "waveform"
        case .transcribing: return "text.viewfinder"
        case .polishing: return "text.alignleft"
        case .inserting: return "arrow.down.to.line"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .idle: return "waveform"
        }
    }

    private var iconColor: Color {
        switch model.phase {
        case .done: return KOKColor.success
        case .failed, .requestingPermission: return KOKColor.warning
        case .listening: return KOKColor.recording
        default: return KOKColor.inkSecondary
        }
    }

    private var primaryText: String {
        if interrupted { return voice.transcript.isEmpty ? "未收到转写" : visibleTranscript }
        switch model.phase {
        case .idle:
            return ""
        case .requestingPermission:
            return VoiceInputService.requiresSpeechPermission
                ? "请在系统弹窗中允许麦克风与语音识别"
                : "请在系统弹窗中允许麦克风"
        case .preparing:
            return "麦克风就绪后再说话"
        case .listening:
            return voice.transcript.isEmpty ? "请说出要输入的文字" : visibleTranscript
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
        if interrupted { return "结束后核对文字，不会自动插入" }
        switch model.phase {
        case .requestingPermission:
            return "授权完成后再开始"
        case .preparing:
            return "等待听写开始"
        case .listening:
            return model.finishHint.isEmpty ? "松开后落入当前光标" : model.finishHint
        case .transcribing, .polishing:
            return model.finishHint.isEmpty ? "完成后会自动继续" : model.finishHint
        case .inserting:
            return ""
        case .done:
            return "在原应用中可尝试 ⌘Z 撤销"
        case .failed:
            return model.finishHint.isEmpty ? "按快捷键重试" : model.finishHint
        case .idle:
            return ""
        }
    }

    private var statusTitle: String {
        if interrupted { return "识别中断" }
        return model.phase == .listening ? "正在听写" : model.phase.title
    }

    /// 概念里的字幕行：「正在听写 · 松开 Fn 后落入当前光标」。
    private var subtitleText: String {
        let title = statusTitle
        let hint = hintText
        if title.isEmpty { return hint }
        if hint.isEmpty { return title }
        return "\(title) · \(hint)"
    }

    private var accessibilitySummary: String {
        let target = model.targetAppName.isEmpty ? "" : "，目标 \(model.targetAppName)"
        return "\(subtitleText)\(target)"
    }

    private func announceIfNeeded(_ phase: VoiceTypingPhase) {
        guard phase != lastAnnouncedPhase else { return }
        lastAnnouncedPhase = phase
        switch phase {
        case .idle:
            break
        case .requestingPermission, .preparing, .inserting, .done, .failed:
            KOKAccessibility.announce(primaryText)
        case .listening:
            KOKAccessibility.announce(accessibilitySummary)
        case .transcribing, .polishing:
            KOKAccessibility.announce(statusTitle)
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
        if interrupted {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(KOKColor.warning)
        } else if model.phase == .listening {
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
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 11) {
                if model.phase == .listening && !interrupted {
                    KOKWaveform(
                        level: voice.audioLevel,
                        bars: 7,
                        barWidth: 3.5,
                        maxHeight: 34,
                        spacing: 3,
                        color: KOKColor.recording
                    )
                }

                Text(primaryText)
                    .font(KOKType.hud)
                    .lineSpacing(2)
                    .foregroundStyle(model.phase == .listening && voice.transcript.isEmpty ? KOKColor.inkSecondary : KOKColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(14)
                    .truncationMode(.head)
                    .contentTransition(.opacity)
            }

            HStack(spacing: 6) {
                statusIndicator
                Text(subtitleText)
                    .font(KOKType.label)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .contentTransition(.opacity)

                Spacer(minLength: 8)

                if !model.targetAppName.isEmpty {
                    Text("→ \(model.targetAppName)")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(KOKColor.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .contentTransition(.opacity)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 13)
        .padding(.bottom, 12)
        .frame(width: VoiceTypingHUDMetrics.width)
        .frame(minHeight: VoiceTypingHUDMetrics.minHeight, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            KOKWarmGlassBackground(cornerRadius: 32)
        }
        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(primaryText)
        .accessibilityValue(accessibilitySummary)
        .accessibilityAddTraits(.updatesFrequently)
        .kokAnimation(KOKMotion.state, value: model.phase)
        .onAppear { announceIfNeeded(model.phase) }
        .onChange(of: model.phase) { _, newPhase in announceIfNeeded(newPhase) }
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

    var isVisible: Bool { panel.isVisible }

    init(model: VoiceTypingHUDModel, voice: VoiceInputService) {
        let panel = NSPanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: VoiceTypingHUDMetrics.width,
                height: VoiceTypingHUDMetrics.minHeight
            ),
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
        let limit = screenVisibleFrame.map { max(VoiceTypingHUDMetrics.minHeight, $0.height - 8) }
            ?? .greatestFiniteMagnitude
        let newHeight = min(max(VoiceTypingHUDMetrics.minHeight, height), limit)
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
