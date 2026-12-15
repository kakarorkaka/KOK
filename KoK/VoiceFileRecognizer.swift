//
//  VoiceFileRecognizer.swift
//  KoK
//
//  开发用：用和实时听写同一套 SFSpeechRecognizer 配置识别本地音频文件。
//  只给离线评测用，不接麦克风、不写历史、不插入文字。
//

import Foundation
import Speech
import AVFoundation

enum VoiceFileRecognitionError: LocalizedError {
    case speechNotAuthorized
    case recognizerUnavailable(String)
    case timedOut
    case speechAnalyzerUnavailable

    var errorDescription: String? {
        switch self {
        case .speechNotAuthorized:
            return "没有语音识别权限"
        case .recognizerUnavailable(let locale):
            return "无法使用语音识别（\(locale)）"
        case .timedOut:
            return "文件识别超时"
        case .speechAnalyzerUnavailable:
            return "这台 Mac 不能使用 SpeechAnalyzer"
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

    /// macOS 26 的新 SpeechAnalyzer 文件识别路线。
    /// 和旧 SFSpeechRecognizer 做同语言、同上下文提示的 A/B。
    @available(macOS 26.0, *)
    static func transcribeWithSpeechAnalyzer(
        url: URL,
        localeIdentifier: String,
        contextualStrings: [String] = []
    ) async throws -> String {
        guard await Permissions.requestSpeech() else {
            throw VoiceFileRecognitionError.speechNotAuthorized
        }
        guard SpeechTranscriber.isAvailable else {
            throw VoiceFileRecognitionError.speechAnalyzerUnavailable
        }
        guard let locale = await SpeechTranscriber.supportedLocale(
            equivalentTo: Locale(identifier: localeIdentifier)
        ) else {
            throw VoiceFileRecognitionError.recognizerUnavailable(localeIdentifier)
        }

        // 开发用：KOK_EVAL_FAST=1 时和实时 progressive 模式一样启用 fastResults，便于比较最终准确率。
        let fastResults = ProcessInfo.processInfo.environment["KOK_EVAL_FAST"] == "1"
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: fastResults ? [.fastResults] : [],
            attributeOptions: [.audioTimeRange]
        )

        // 系统模型是共享的；已经装好时这里通常直接返回 nil。
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await installation.downloadAndInstall()
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let terms = VoiceInputService.builtInTerms + contextualStrings
        if !terms.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = terms
            try await analyzer.setContext(context)
        }

        let audioFile = try AVAudioFile(forReading: url)
        let resultTask = Task { () throws -> String in
            var finalText = ""
            var latestText = ""
            for try await result in transcriber.results {
                let chunk = String(result.text.characters)
                if result.isFinal {
                    finalText += chunk
                } else {
                    latestText = chunk
                }
            }
            return finalText.isEmpty ? latestText : finalText
        }

        do {
            let lastTime = try await analyzer.analyzeSequence(from: audioFile)
            if let lastTime {
                try await analyzer.finalizeAndFinish(through: lastTime)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await resultTask.value
        } catch {
            await analyzer.cancelAndFinishNow()
            resultTask.cancel()
            throw error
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
