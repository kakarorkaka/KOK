import SwiftUI

struct VoiceQuestionView: View {
    @ObservedObject var viewModel: ChatViewModel
    let onDismiss: (() -> Void)?

    private var interrupted: Bool { viewModel.voice.errorMessage != nil }
    private var recording: Bool { viewModel.isListening && viewModel.voice.isRecording && !interrupted }

    private var status: String {
        if interrupted { return "语音提问 · 识别中断" }
        guard viewModel.isListening else { return "语音提问 · 正在转写" }
        return recording ? "语音提问 · 正在听" : "语音提问 · 准备中"
    }

    private var preview: String {
        if interrupted { return viewModel.voice.transcript.isEmpty ? "未收到转写" : viewModel.voice.transcript }
        if viewModel.isListening && !recording { return "麦克风就绪后再说话" }
        if !viewModel.voice.transcript.isEmpty { return viewModel.voice.transcript }
        return recording ? viewModel.voiceListeningPrompt : viewModel.voiceTranscribingPrompt
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(recording ? KOKColor.recording : KOKColor.inkMuted)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(status)
                        .font(KOKType.label.weight(.semibold))
                        .foregroundStyle(KOKColor.inkSecondary)
                        .contentTransition(.opacity)
                }
                Spacer()
                Button {
                    viewModel.cancelVoice()
                    onDismiss?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(IconButtonStyle())
                .foregroundStyle(KOKColor.inkSecondary)
                .help("取消，不发送")
                .accessibilityLabel("取消语音提问")
            }
            .padding(.horizontal, 12)
            .frame(height: 44)

            VStack(spacing: 12) {
                Spacer(minLength: 0)

                KOKWaveform(
                    level: viewModel.voice.audioLevel,
                    bars: 7,
                    barWidth: 4,
                    maxHeight: 46,
                    spacing: 4,
                    color: recording ? KOKColor.recording : KOKColor.inkMuted
                )
                .frame(height: 54)
                .accessibilityHidden(true)
                .opacity(recording ? 1 : 0.38)

                Text(preview)
                    .font(KOKType.display)
                    .lineSpacing(4)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .truncationMode(.head)
                    .foregroundStyle(viewModel.voice.transcript.isEmpty ? KOKColor.inkSecondary : KOKColor.ink)
                    .contentTransition(.opacity)

                // 倒计时只在最后 10 秒出现；常驻计时会抢走转写的注意力。
                if viewModel.isListening, let remaining = viewModel.voiceSecondsRemaining,
                   VoiceCountdown.isNearLimit(remainingSeconds: remaining) {
                    Text(VoiceCountdown.warningText(remainingSeconds: remaining))
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.warning)
                        .contentTransition(.numericText(countsDown: true))
                        .transition(.opacity)
                }

                Text(interrupted ? "结束后请核对已识别的内容，不会自动发送" : viewModel.voiceHint)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .kokAnimation(KOKMotion.state, value: viewModel.isListening)
        .kokAnimation(KOKMotion.state, value: viewModel.voiceSecondsRemaining)
    }
}
