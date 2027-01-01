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
        case .listening: return "正在听写"
        case .transcribing: return "正在转写"
        case .polishing: return "正在整理"
        case .inserting: return "正在插入"
        case .done: return "已插入"
        case .failed: return "未完成"
        }
    }
}

enum VoiceTypingHUDMetrics {
    static let width: CGFloat = 344
    static let minHeight: CGFloat = 88
    /// 最多六行正文；再长的转写只展示最新片段，避免预览高于屏幕或被窗口裁掉。
    static let maxHeight: CGFloat = 212
    static let maxMessageLines = 6
    static let cornerRadius: CGFloat = 22
    static let horizontalPadding: CGFloat = 14
    static let verticalPadding: CGFloat = 12
    static let iconSlotSize: CGFloat = 28
    static let targetMaxWidth: CGFloat = 140
}

/// 真实输入电平到音量条高度的唯一映射；HUD 不自行生成节奏或假波形。
enum VoiceTypingHUDAudioLevel {
    private static let minimumVisualLevel: CGFloat = 0.18

    static func normalized(_ level: CGFloat) -> CGFloat {
        guard level.isFinite else { return 0 }
        return min(1, max(0, level))
    }

    static func barHeights(
        level: CGFloat,
        count: Int = 5,
        maxHeight: CGFloat = 24
    ) -> [CGFloat] {
        guard count > 0, maxHeight > 0 else { return [] }
        let normalizedLevel = normalized(level)
        let center = CGFloat(max(count - 1, 1)) / 2
        return (0..<count).map { index in
            let distance = abs(CGFloat(index) - center) / center
            let centerBoost = 1 - 0.58 * distance
            let visualLevel = max(minimumVisualLevel, normalizedLevel)
            return max(3, maxHeight * centerBoost * visualLevel)
        }
    }
}

enum VoiceTypingHUDAccessibility {
    static func label(status: String, primary: String) -> String {
        [status, primary].filter { !$0.isEmpty }.joined(separator: "，")
    }

    static func value(hint: String, targetAppName: String) -> String {
        var parts: [String] = []
        if !hint.isEmpty { parts.append(hint) }
        if !targetAppName.isEmpty { parts.append("目标 \(targetAppName)") }
        return parts.joined(separator: "，")
    }

    static func announcementKey(phase: VoiceTypingPhase, interrupted: Bool) -> String {
        interrupted ? "识别中断" : phase.title
    }
}

@MainActor
final class VoiceTypingHUDModel: ObservableObject {
    @Published var phase: VoiceTypingPhase = .idle
    @Published var message = ""
    @Published var targetAppName = ""
    @Published var finishHint = ""
    @Published var translating = false
}

// MARK: - HUD

struct VoiceTypingHUDView: View {
    @ObservedObject var model: VoiceTypingHUDModel
    @ObservedObject var voice: VoiceInputService
    /// 转写变长时把内容高度报给面板，窗口跟着长高，避免只显示三行。
    var onHeightChange: ((CGFloat) -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var lastAnnouncementKey = ""

    private var interrupted: Bool {
        (model.phase == .listening || model.phase == .transcribing) && voice.errorMessage != nil
    }

    private var iconName: String {
        if interrupted { return "exclamationmark.triangle.fill" }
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

    private var statusColor: Color {
        if interrupted { return KOKColor.warning }
        switch model.phase {
        case .done: return KOKColor.success
        case .failed, .requestingPermission: return KOKColor.warning
        case .listening: return KOKColor.recording
        default: return secondaryInk
        }
    }

    private var primaryInk: Color {
        KOKColor.ink
    }

    private var secondaryInk: Color {
        KOKColor.inkSecondary
    }

    private var primaryTextColor: Color {
        model.phase == .listening && voice.transcript.isEmpty ? secondaryInk : primaryInk
    }

    /// 音量条直接读取识别服务发布的实际电平，并在这里统一截断异常值。
    var displayedAudioLevel: CGFloat {
        VoiceTypingHUDAudioLevel.normalized(voice.audioLevel)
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
            return model.message.isEmpty ? "没听清内容，请再说一次" : model.message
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
        if model.phase == .polishing && model.translating { return "正在翻译为英文" }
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

    private var accessibleLabel: String {
        VoiceTypingHUDAccessibility.label(status: statusTitle, primary: primaryText)
    }

    private var accessibleValue: String {
        VoiceTypingHUDAccessibility.value(
            hint: hintText,
            targetAppName: model.targetAppName
        )
    }

    private func announceIfNeeded(_ phase: VoiceTypingPhase) {
        let key = VoiceTypingHUDAccessibility.announcementKey(
            phase: phase,
            interrupted: interrupted
        )
        guard !key.isEmpty else {
            lastAnnouncementKey = ""
            return
        }
        guard key != lastAnnouncementKey else { return }
        lastAnnouncementKey = key

        if interrupted {
            let target = model.targetAppName.isEmpty ? "" : "目标 \(model.targetAppName)"
            let parts = [statusTitle, hintText, target].filter { !$0.isEmpty }
            KOKAccessibility.announce(parts.joined(separator: "。"))
            return
        }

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
        let tail = text.suffix(220)
        return tail.startIndex == text.startIndex ? text : "…" + tail
    }

    private var surfaceShape: RoundedRectangle {
        RoundedRectangle(
            cornerRadius: VoiceTypingHUDMetrics.cornerRadius,
            style: .continuous
        )
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        Color.primary.opacity(
                            colorSchemeContrast == .increased ? 0.12 : 0.06
                        )
                    )

                if model.phase == .listening && !interrupted {
                    VoiceTypingHUDLevelMeter(level: displayedAudioLevel)
                        .transition(.opacity)
                } else {
                    Image(systemName: iconName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(statusColor)
                        .contentTransition(
                            reduceMotion ? .opacity : .symbolEffect(.replace)
                        )
                        .transition(.opacity)
                }
            }
            .frame(
                width: VoiceTypingHUDMetrics.iconSlotSize,
                height: VoiceTypingHUDMetrics.iconSlotSize
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(statusTitle.isEmpty ? " " : statusTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(statusColor)
                        .lineLimit(1)
                        .layoutPriority(1)
                        .contentTransition(.opacity)

                    Spacer(minLength: 4)

                    if !model.targetAppName.isEmpty {
                        Label(model.targetAppName, systemImage: "arrow.right")
                            .font(KOKType.label)
                            .foregroundStyle(secondaryInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(
                                maxWidth: VoiceTypingHUDMetrics.targetMaxWidth,
                                alignment: .trailing
                            )
                            .contentTransition(.opacity)
                    }
                }

                Text(primaryText.isEmpty ? " " : primaryText)
                    .font(KOKType.hud)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(primaryTextColor)
                    .lineLimit(VoiceTypingHUDMetrics.maxMessageLines)
                    .truncationMode(.head)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentTransition(.opacity)

                Text(hintText.isEmpty ? " " : hintText)
                    .font(KOKType.caption)
                    .foregroundStyle(secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, VoiceTypingHUDMetrics.horizontalPadding)
        .padding(.vertical, VoiceTypingHUDMetrics.verticalPadding)
        .frame(width: VoiceTypingHUDMetrics.width)
        .frame(
            minHeight: VoiceTypingHUDMetrics.minHeight,
            maxHeight: VoiceTypingHUDMetrics.maxHeight,
            alignment: .topLeading
        )
        // 在限高外取理想尺寸，否则旧窗口的高度会反过来限制测量，导致长转写无法撑开面板。
        .fixedSize(horizontal: false, vertical: true)
        .background(KOKChatPanelBackground(cornerRadius: VoiceTypingHUDMetrics.cornerRadius))
        .overlay {
            surfaceShape.strokeBorder(
                Color.primary.opacity(colorSchemeContrast == .increased ? 0.32 : 0.10),
                lineWidth: colorSchemeContrast == .increased ? 1.5 : 1
            )
        }
        .clipShape(surfaceShape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibleLabel)
        .accessibilityValue(accessibleValue)
        .accessibilityAddTraits(.updatesFrequently)
        .kokAnimation(KOKMotion.state, value: model.phase)
        .onAppear { announceIfNeeded(model.phase) }
        .onChange(of: model.phase) { _, newPhase in announceIfNeeded(newPhase) }
        .onChange(of: interrupted) { _, _ in announceIfNeeded(model.phase) }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { _, height in
            onHeightChange?(height)
        }
    }
}

private struct VoiceTypingHUDLevelMeter: View {
    let level: CGFloat

    private let barWidth: CGFloat = 2.5
    private let spacing: CGFloat = 2.5

    var body: some View {
        let normalizedLevel = VoiceTypingHUDAudioLevel.normalized(level)
        let heights = VoiceTypingHUDAudioLevel.barHeights(level: normalizedLevel)

        HStack(alignment: .center, spacing: spacing) {
            ForEach(heights.indices, id: \.self) { index in
                Capsule()
                    .fill(KOKColor.recording)
                    .frame(width: barWidth, height: heights[index])
            }
        }
        .frame(
            width: CGFloat(heights.count) * barWidth
                + CGFloat(max(heights.count - 1, 0)) * spacing,
            height: 24
        )
        .kokAnimation(KOKMotion.feedback, value: normalizedLevel)
        .accessibilityHidden(true)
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
