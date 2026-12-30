import AppKit
import Combine

/// 动作面板内的录音只填回本面板的草稿。它没有执行模型或写回其它应用的权限。
@MainActor
final class ActionSpeech: ObservableObject {
    enum Destination { case source, instruction }
    enum Phase { case idle, preparing, listening, finishing }
    @Published private(set) var phase = Phase.idle
    var active: Bool { phase != .idle }
    private var operation: Task<Void, Never>?
    private var durationLimit: Task<Void, Never>?
    private var token = UUID()
    private var destination = Destination.source
    private var onResult: ((Destination, String, String?) -> Void)?
    private let recognizer: VoiceRecognizing
    private let authorize: () async -> Bool
    private let timeout: Duration
    var canListen: () -> Bool = { true }

    convenience init() {
        self.init(recognizer: VoiceInputService(), authorize: {
            if !VoiceInputService.needsPermission { return true }
            let permissions = await VoiceInputService.requestPermissions()
            return VoiceInputService.permissionGranted(microphone: permissions.microphone, speech: permissions.speech)
        })
    }

    init(recognizer: VoiceRecognizing, timeout: Duration = .seconds(60), authorize: @escaping () async -> Bool) {
        self.recognizer = recognizer
        self.authorize = authorize
        self.timeout = timeout
    }

    func start(_ destination: Destination, receive: @escaping (Destination, String, String?) -> Void) {
        guard !active else { return }
        self.destination = destination
        onResult = receive
        let id = UUID()
        token = id
        phase = .preparing
        operation = Task { [weak self] in
            guard let self else { return }
            let allowed = await authorize()
            guard id == token, !Task.isCancelled else { return }
            guard allowed else { finishWith("", warning: "请允许麦克风和所需的语音识别权限，或直接输入。"); return }
            guard canListen() else { finishWith("", warning: "动作面板已失去焦点，请重新开始听写。"); return }
            let locale = UserDefaults.standard.string(forKey: "voice_locale") ?? VoiceLocale.chinese.rawValue
            let started = await VoiceRecoveryPolicy.runWithDeadline(seconds: 12) { [recognizer] in
                do {
                    try await recognizer.start(localeIdentifier: locale, contextualStrings: [])
                    return recognizer.isRecording
                } catch { return false }
            }
            guard id == token, !Task.isCancelled else { return }
            guard case .value(true) = started, canListen() else {
                finishWith("", warning: "录音没有开始，请检查麦克风或识别服务。")
                return
            }
            phase = .listening
            durationLimit = Task { [weak self, timeout] in
                do { try await Task.sleep(for: timeout) } catch { return }
                if self?.token == id { self?.finish() }
            }
        }
    }

    func finish() {
        guard phase == .listening else { return }
        durationLimit?.cancel()
        phase = .finishing
        let id = token
        operation = Task { [weak self] in
            guard let self, id == token else { return }
            let result = await VoiceRecoveryPolicy.runWithDeadline(seconds: 10) { [recognizer] in
                await recognizer.finish()
            }
            guard id == token, !Task.isCancelled else { return }
            let raw: String
            var partial = recognizer.errorMessage != nil
            if case .value(let text) = result { raw = text } else { raw = recognizer.transcript; partial = true }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            finishWith(text, warning: text.isEmpty ? "没听到文字，请重试。" : (partial ? "转写不完整，请先核对。" : nil))
        }
    }

    func cancel() {
        guard active else { return }
        token = UUID()
        operation?.cancel(); operation = nil
        durationLimit?.cancel(); durationLimit = nil
        recognizer.cancel()
        onResult = nil
        phase = .idle
    }

    private func finishWith(_ text: String, warning: String?) {
        let callback = onResult
        cancel()
        callback?(destination, text, warning)
    }
}
