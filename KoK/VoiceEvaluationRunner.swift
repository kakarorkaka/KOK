//
//  VoiceEvaluationRunner.swift
//  KoK
//
//  开发用离线评测：
//  用 KOK_EVAL_MANIFEST 指向的 JSON 清单，逐条跑「系统文件识别 → 同一套整理提示/模型」，
//  把原始转写、最终文本、延迟和 token usage 写成 JSONL。
//  不启动快捷键、不显示 HUD、不写历史、不插入文字。
//
//  清单格式：[{ "id": "N01", "file": "/abs/path.m4a",
//              "targetApp": "微信", "reference": "逐字参考" }]
//

import Foundation
import AVFoundation

private struct VoiceEvalManifestEntry: Codable {
    let id: String
    let file: String
    let targetApp: String
    let reference: String?
}

private struct VoiceEvalRecord: Codable {
    let id: String
    let file: String
    let targetApp: String
    let reference: String?

    let rawTranscript: String
    let finalText: String
    let cleanupOutcome: String
    let cleanupError: String?

    let modelName: String?
    let disableThinking: Bool?
    let aiEnabled: Bool
    let appToneEnabled: Bool
    let locale: String
    let sttBackend: String
    let audioDuration: TimeInterval?
    let sttLatency: TimeInterval
    let llmLatency: TimeInterval?
    let totalLatency: TimeInterval
    let promptChars: Int?

    let inputTokens: Int?
    let outputTokens: Int?
    let cachedInputTokens: Int?
    let reasoningTokens: Int?
    let rawChars: Int
    let finalChars: Int
    let createdAt: Date
}

private enum CleanupAttempt {
    case success(LLMCompletion)
    case failure(String)
    case timeout
}

@MainActor
enum VoiceEvaluationRunner {
    static var isRequested: Bool {
        ProcessInfo.processInfo.environment["KOK_EVAL_MANIFEST"] != nil
    }

    static func run() async -> Int32 {
        let env = ProcessInfo.processInfo.environment
        guard let manifestPath = env["KOK_EVAL_MANIFEST"], !manifestPath.isEmpty else {
            print("KOK_EVAL_MANIFEST is not set")
            return 2
        }
        let manifestURL = URL(fileURLWithPath: manifestPath)
        guard let data = try? Data(contentsOf: manifestURL) else {
            print("cannot read manifest: \(manifestPath)")
            return 2
        }
        let entries: [VoiceEvalManifestEntry]
        do {
            entries = try JSONDecoder().decode([VoiceEvalManifestEntry].self, from: data)
        } catch {
            print("invalid manifest: \(error.localizedDescription)")
            return 2
        }
        guard !entries.isEmpty else {
            print("manifest has no entries")
            return 2
        }

        let requestedBackend = (env["KOK_EVAL_STT"] ?? "sfspeech").lowercased()
        let sttBackend: String
        switch requestedBackend {
        case "sfspeech":
            sttBackend = "sfspeech"
        case "speechanalyzer", "sa":
            sttBackend = "speechanalyzer"
        default:
            print("unsupported KOK_EVAL_STT=\(requestedBackend); use sfspeech or speechanalyzer")
            return 2
        }

        let outputURL: URL
        if let outputPath = env["KOK_EVAL_OUTPUT"], !outputPath.isEmpty {
            outputURL = URL(fileURLWithPath: outputPath)
        } else {
            outputURL = manifestURL.deletingLastPathComponent()
                .appendingPathComponent("voice-eval-\(Int(Date().timeIntervalSince1970)).jsonl")
        }
        try? FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        guard let outputHandle = try? FileHandle(forWritingTo: outputURL) else {
            print("cannot open output: \(outputURL.path)")
            return 2
        }
        defer { try? outputHandle.close() }

        let engineManager = EngineManager.shared
        let locale = env["KOK_EVAL_LOCALE"]?.isEmpty == false
            ? env["KOK_EVAL_LOCALE"]!
            : engineManager.voiceLocale
        let onDeviceOverride: Bool? = env["KOK_EVAL_ON_DEVICE"].map { $0 != "0" }
        let aiEnabled = env["KOK_EVAL_AI"].map { $0 != "0" }
            ?? (UserDefaults.standard.object(forKey: "voice_typing_polish") as? Bool ?? true)
        let appToneEnabled = UserDefaults.standard.object(forKey: "voice_typing_app_tone") as? Bool ?? true
        let cleanupEngine = engineManager.voiceCleanupEngine
        let thinkingOverride: Bool?
        switch env["KOK_EVAL_THINKING"]?.lowercased() {
        case "on": thinkingOverride = false
        case "off": thinkingOverride = true
        default: thinkingOverride = nil
        }
        let disableThinking = thinkingOverride
            ?? (UserDefaults.standard.object(forKey: "voice_typing_disable_thinking") as? Bool ?? true)
        let timeout = Double(env["KOK_EVAL_TIMEOUT_SECONDS"] ?? "") ?? 8

        // 和实时听写一样：自定义词典 + 服务商/模型名 作为识别提示。
        let engineTerms = engineManager.providers.flatMap { provider in
            [provider.name] + provider.models.map(\.name)
        }
        var seen = Set<String>()
        let hints = (VoiceDictionaryStore.shared.terms + engineTerms).filter {
            seen.insert($0.lowercased()).inserted
        }
        let contextualStrings = Array(hints.prefix(24))

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        print("eval: entries=\(entries.count) locale=\(locale) stt=\(sttBackend) ai=\(aiEnabled) thinkingDisabled=\(disableThinking) engine=\(cleanupEngine?.name ?? "nil")")

        for entry in entries {
            let filePath = entry.file.hasPrefix("/")
                ? entry.file
                : manifestURL.deletingLastPathComponent().appendingPathComponent(entry.file).path
            let audioURL = URL(fileURLWithPath: filePath)
            let audioDuration = Self.duration(of: audioURL)

            let start = Date()
            var raw = ""
            var sttError: String?
            do {
                let text: String
                if sttBackend == "speechanalyzer" {
                    if #available(macOS 26.0, *) {
                        text = try await VoiceFileRecognizer.transcribeWithSpeechAnalyzer(
                            url: audioURL,
                            localeIdentifier: locale,
                            contextualStrings: contextualStrings
                        )
                    } else {
                        throw VoiceFileRecognitionError.speechAnalyzerUnavailable
                    }
                } else {
                    text = try await VoiceFileRecognizer.transcribe(
                        url: audioURL,
                        localeIdentifier: locale,
                        contextualStrings: contextualStrings,
                        requiresOnDevice: onDeviceOverride
                    )
                }
                raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                sttError = error.localizedDescription
            }
            let sttLatency = Date().timeIntervalSince(start)

            var finalText = raw
            var cleanupOutcome = "disabled"
            var cleanupError: String?
            var llmLatency: TimeInterval?
            var promptChars: Int?
            var completion: LLMCompletion?
            var modelName: String?
            var effectiveDisableThinking: Bool?

            if let sttError {
                cleanupOutcome = "sttError"
                cleanupError = sttError
            } else if raw.isEmpty {
                cleanupOutcome = "sttEmpty"
                cleanupError = "系统语音识别没有返回文字"
            } else if aiEnabled {
                guard let config = cleanupEngine else {
                    cleanupOutcome = "noEngine"
                    cleanupError = "没有可用的语音整理模型"
                    writeRecord(
                        id: entry.id, filePath: filePath, targetApp: entry.targetApp,
                        reference: entry.reference,
                        raw: raw, final: finalText, outcome: cleanupOutcome,
                        error: cleanupError, modelName: nil, disableThinking: nil,
                        aiEnabled: aiEnabled, appToneEnabled: appToneEnabled,
                        locale: locale, sttBackend: sttBackend,
                        audioDuration: audioDuration,
                        sttLatency: sttLatency, llmLatency: nil,
                        promptChars: nil, completion: nil,
                        outputHandle: outputHandle, encoder: encoder
                    )
                    print("\(entry.id): sttOK chars=\(raw.count) cleanup=noEngine")
                    continue
                }

                modelName = config.modelName
                effectiveDisableThinking = disableThinking
                let prompt = VoicePolishPrompt.systemPrompt(
                    appName: entry.targetApp,
                    bundleIdentifier: nil,
                    terms: VoiceDictionaryStore.shared.terms,
                    appToneEnabled: appToneEnabled
                )
                promptChars = prompt.count
                let messages = [
                    ChatMessage(role: .system, content: prompt),
                    ChatMessage(role: .user, content: raw)
                ]

                let llmStart = Date()
                let attempt = await Self.completeWithTimeout(
                    messages: messages,
                    using: config,
                    disableThinking: disableThinking,
                    seconds: timeout
                )
                llmLatency = Date().timeIntervalSince(llmStart)

                switch attempt {
                case .success(let result):
                    completion = result
                    let polished = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if polished.isEmpty {
                        cleanupOutcome = "empty"
                        cleanupError = "整理结果为空"
                    } else {
                        finalText = polished
                        cleanupOutcome = "success"
                        cleanupError = nil
                    }
                case .failure(let message):
                    cleanupOutcome = "error"
                    cleanupError = message
                case .timeout:
                    cleanupOutcome = "timeout"
                    cleanupError = "整理超过 \(String(format: "%.1f", timeout)) 秒，线上会回退到原始转写"
                }
            } else {
                cleanupOutcome = "disabled"
                cleanupError = nil
            }

            writeRecord(
                id: entry.id, filePath: filePath, targetApp: entry.targetApp,
                reference: entry.reference,
                raw: raw, final: finalText, outcome: cleanupOutcome,
                error: cleanupError, modelName: modelName,
                disableThinking: effectiveDisableThinking,
                aiEnabled: aiEnabled, appToneEnabled: appToneEnabled,
                locale: locale, sttBackend: sttBackend,
                audioDuration: audioDuration,
                sttLatency: sttLatency, llmLatency: llmLatency,
                promptChars: promptChars, completion: completion,
                outputHandle: outputHandle, encoder: encoder
            )
            print("\(entry.id): duration=\(String(format: "%.1f", audioDuration ?? 0))s rawChars=\(raw.count) cleanup=\(cleanupOutcome) finalChars=\(finalText.count) stt=\(String(format: "%.2f", sttLatency))s llm=\(llmLatency.map { String(format: "%.2f", $0) } ?? "-")s")
        }

        print("eval done, output=\(outputURL.path)")
        return 0
    }

    private static func writeRecord(
        id: String,
        filePath: String,
        targetApp: String,
        reference: String?,
        raw: String,
        final: String,
        outcome: String,
        error: String?,
        modelName: String?,
        disableThinking: Bool?,
        aiEnabled: Bool,
        appToneEnabled: Bool,
        locale: String,
        sttBackend: String,
        audioDuration: TimeInterval?,
        sttLatency: TimeInterval,
        llmLatency: TimeInterval?,
        promptChars: Int?,
        completion: LLMCompletion?,
        outputHandle: FileHandle,
        encoder: JSONEncoder
    ) {
        let record = VoiceEvalRecord(
            id: id,
            file: filePath,
            targetApp: targetApp,
            reference: reference,
            rawTranscript: raw,
            finalText: final,
            cleanupOutcome: outcome,
            cleanupError: error,
            modelName: modelName,
            disableThinking: disableThinking,
            aiEnabled: aiEnabled,
            appToneEnabled: appToneEnabled,
            locale: locale,
            sttBackend: sttBackend,
            audioDuration: audioDuration,
            sttLatency: sttLatency,
            llmLatency: llmLatency,
            totalLatency: sttLatency + (llmLatency ?? 0),
            promptChars: promptChars,
            inputTokens: completion?.usage?.inputTokens,
            outputTokens: completion?.usage?.outputTokens,
            cachedInputTokens: completion?.usage?.cachedInputTokens,
            reasoningTokens: completion?.usage?.reasoningTokens,
            rawChars: raw.count,
            finalChars: final.count,
            createdAt: Date()
        )

        guard var data = try? encoder.encode(record) else { return }
        data.append(0x0A)
        try? outputHandle.write(contentsOf: data)
    }

    private static func completeWithTimeout(
        messages: [ChatMessage],
        using config: EngineConfig,
        disableThinking: Bool,
        seconds: TimeInterval
    ) async -> CleanupAttempt {
        await withTaskGroup(of: CleanupAttempt.self) { group in
            group.addTask { @MainActor in
                do {
                    let completion = try await LLMClient().completeWithUsage(
                        messages: messages,
                        using: config,
                        disableThinking: disableThinking
                    )
                    return .success(completion)
                } catch {
                    return .failure(error.localizedDescription)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, seconds) * 1_000_000_000))
                return .timeout
            }
            let first = await group.next() ?? .timeout
            group.cancelAll()
            return first
        }
    }

    private static func duration(of url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        guard rate > 0 else { return nil }
        return Double(file.length) / rate
    }
}
