//
//  VoiceFileRecognizer.swift
//  KoK
//
//  开发用：用和实时听写同一套 SFSpeechRecognizer 配置识别本地音频文件。
//  只给离线评测用，不接麦克风、不写历史、不插入文字。
//

import Foundation
import Speech

enum VoiceFileRecognitionError: LocalizedError {
    case speechNotAuthorized
    case recognizerUnavailable(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .speechNotAuthorized:
            return "没有语音识别权限"
        case .recognizerUnavailable(let locale):
            return "无法使用语音识别（\(locale)）"
        case .timedOut:
            return "文件识别超时"
        }
    }
}

@MainActor
enum VoiceFileRecognizer {
    static func transcribe(
        url: URL,
        localeIdentifier: String,
        contextualStrings: [String] = [],
        requiresOnDevice: Bool? = nil
    ) async throws -> String {
        guard await Permissions.requestSpeech() else {
            throw VoiceFileRecognitionError.speechNotAuthorized
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)) else {
            throw VoiceFileRecognitionError.recognizerUnavailable(localeIdentifier)
        }
        guard recognizer.isAvailable else {
            throw VoiceFileRecognitionError.recognizerUnavailable(localeIdentifier)
        }

        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation
        // 和实时听写保持一致：有本地模型就本地识别。
        request.requiresOnDeviceRecognition = requiresOnDevice ?? recognizer.supportsOnDeviceRecognition
        request.contextualStrings = VoiceInputService.builtInTerms + contextualStrings

        return try await withCheckedThrowingContinuation { continuation in
            let gate = RecognitionGate()
            var task: SFSpeechRecognitionTask?
            task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    gate.resume {
                        continuation.resume(returning: result.bestTranscription.formattedString)
                    }
                } else if let error {
                    gate.resume {
                        continuation.resume(throwing: error)
                    }
                }
            }

            // 单文件正常几秒内会结束；超过这个时间就别把评测挂死。
            DispatchQueue.main.asyncAfter(deadline: .now() + 75) {
                gate.resume {
                    task?.cancel()
                    continuation.resume(throwing: VoiceFileRecognitionError.timedOut)
                }
            }
        }
    }
}

private final class RecognitionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false

    func resume(_ block: () -> Void) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        block()
    }
}
