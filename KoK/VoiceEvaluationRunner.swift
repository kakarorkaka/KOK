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
    /// 可选：直接给原始转写，跳过语音识别，用于快速对比提示词和整理档位。
    let transcript: String?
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
    let polishLevel: String?
    let polishLatency: TimeInterval?
    let polishRoute: String?
    let polishStatus: String?
    let polishRepairAttempted: Bool?
    let rawGuardViolations: [String]?
    let finalGuardViolations: [String]?

    let modelName: String?
    let disableThinking: Bool?
    let aiEnabled: Bool
    let usedAI: Bool?
    let aiApplied: Bool?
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
        let polishLevel: VoicePolishLevel
        if let requestedLevel = env["KOK_EVAL_LEVEL"]?.lowercased(), !requestedLevel.isEmpty {
            guard let parsedLevel = VoicePolishLevel(rawValue: requestedLevel) else {
                print("unsupported KOK_EVAL_LEVEL=\(requestedLevel); use light, standard or formal")
                return 2
            }
            polishLevel = parsedLevel
        } else {
            polishLevel = VoicePolishLevel.current()
        }

        let contextualStrings = VoiceDictionaryStore.shared.contextualStrings()

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        print("eval: entries=\(entries.count) locale=\(locale) stt=\(sttBackend) ai=\(aiEnabled) thinkingDisabled=\(disableThinking) level=\(polishLevel.rawValue) engine=\(cleanupEngine?.name ?? "nil")")

        for entry in entries {
            let filePath = entry.file.hasPrefix("/")
                ? entry.file
                : manifestURL.deletingLastPathComponent().appendingPathComponent(entry.file).path
            let audioURL = URL(fileURLWithPath: filePath)
            let audioDuration = Self.duration(of: audioURL)

            let start = ProcessInfo.processInfo.systemUptime
            var raw = ""
            var sttError: String?
            var recordSTTBackend = sttBackend
            var sttLatency: TimeInterval = 0

            if let transcript = entry.transcript {
                raw = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                recordSTTBackend = "provided"
            } else {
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
                sttLatency = ProcessInfo.processInfo.systemUptime - start
            }

            var finalText = raw
            var cleanupOutcome = "disabled"
            var cleanupError: String?
            var polish: VoicePolishMetrics?
            var promptChars: Int?
            var usage: LLMUsage?
            var modelName: String?
            var effectiveDisableThinking: Bool?
            var rawGuardViolations: [String]?
            var finalGuardViolations: [String]?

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
                        locale: locale, sttBackend: recordSTTBackend,
                        audioDuration: audioDuration,
                        sttLatency: sttLatency, polish: nil,
                        promptChars: nil, usage: nil,
                        polishLevel: polishLevel.rawValue,
                        rawGuardViolations: nil,
                        finalGuardViolations: nil,
                        outputHandle: outputHandle, encoder: encoder
                    )
                    print("\(entry.id): sttOK chars=\(raw.count) cleanup=noEngine")
                    continue
                }

                let terms = VoiceDictionaryStore.shared.dictationTerms(matching: raw)
                let direct = VoicePolishRoute.isDirect(config: config)
                let polishStart = ProcessInfo.processInfo.systemUptime
                let outcome = await VoicePolishFlow.run(
                    raw: raw,
                    context: VoicePolishContext(
                        level: polishLevel,
                        appName: entry.targetApp,
                        bundleIdentifier: nil,
                        terms: terms,
                        appToneEnabled: appToneEnabled
                    ),
                    config: config,
                    disableThinking: disableThinking,
                    timeout: timeout
                )
                let latency = ProcessInfo.processInfo.systemUptime - polishStart
                let resolution = VoiceRecoveryPolicy.resolve(raw: raw, outcome: outcome)
                let metrics = VoicePolishMetrics(
                    outcome: outcome, resolution: resolution, direct: direct, latency: latency
                )
                polish = metrics
                if metrics.usedAI {
                    modelName = config.modelName
                    effectiveDisableThinking = disableThinking
                    usage = outcome.usage
                    promptChars = VoicePolishPrompt.systemPrompt(
                        appName: entry.targetApp,
                        bundleIdentifier: nil,
                        terms: terms,
                        appToneEnabled: appToneEnabled,
                        level: polishLevel
                    ).count
                }
                rawGuardViolations = outcome.initialViolations.map(\.repairDescription)
                finalGuardViolations = outcome.finalViolations.map(\.repairDescription)

                finalText = resolution.text
                if resolution.usedPolishedText {
                    cleanupOutcome = "success"
                    cleanupError = nil
                } else {
                    switch outcome.failure {
                    case .timeout:
                        cleanupOutcome = "timeout"
                        cleanupError = "整理超过 \(String(format: "%.1f", timeout)) 秒，线上会回退到原始转写"
                    case .error(let message):
                        cleanupOutcome = "error"
                        cleanupError = message
                    case .empty:
                        cleanupOutcome = "empty"
                        cleanupError = "整理结果为空"
                    case .guardRejected(let violations):
                        cleanupOutcome = "guardRejected"
                        cleanupError = violations.map(\.repairDescription).joined(separator: "；")
                    case nil:
                        cleanupOutcome = "empty"
                        cleanupError = "没有整理结果"
                    }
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
                locale: locale, sttBackend: recordSTTBackend,
                audioDuration: audioDuration,
                sttLatency: sttLatency, polish: polish,
                promptChars: promptChars, usage: usage,
                polishLevel: polishLevel.rawValue,
                rawGuardViolations: rawGuardViolations,
                finalGuardViolations: finalGuardViolations,
                outputHandle: outputHandle, encoder: encoder
            )
            print("\(entry.id): duration=\(String(format: "%.1f", audioDuration ?? 0))s rawChars=\(raw.count) cleanup=\(cleanupOutcome) finalChars=\(finalText.count) level=\(polishLevel.rawValue) stt=\(String(format: "%.2f", sttLatency))s route=\(polish?.route ?? "-") llm=\(polish?.llmLatency.map { String(format: "%.2fs", $0) } ?? "-")")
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
        polish: VoicePolishMetrics?,
        promptChars: Int?,
        usage: LLMUsage?,
        polishLevel: String?,
        rawGuardViolations: [String]?,
        finalGuardViolations: [String]?,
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
            polishLevel: polishLevel,
            polishLatency: polish?.latency,
            polishRoute: polish?.route,
            polishStatus: polish?.status,
            polishRepairAttempted: polish?.repairAttempted,
            rawGuardViolations: rawGuardViolations,
            finalGuardViolations: finalGuardViolations,
            modelName: modelName,
            disableThinking: disableThinking,
            aiEnabled: aiEnabled,
            usedAI: polish?.usedAI ?? false,
            aiApplied: polish?.aiApplied ?? false,
            appToneEnabled: appToneEnabled,
            locale: locale,
            sttBackend: sttBackend,
            audioDuration: audioDuration,
            sttLatency: sttLatency,
            llmLatency: polish?.llmLatency,
            totalLatency: sttLatency + (polish?.latency ?? 0),
            promptChars: promptChars,
            inputTokens: usage?.inputTokens,
            outputTokens: usage?.outputTokens,
            cachedInputTokens: usage?.cachedInputTokens,
            reasoningTokens: usage?.reasoningTokens,
            rawChars: raw.count,
            finalChars: final.count,
            createdAt: Date()
        )

        guard var data = try? encoder.encode(record) else { return }
        data.append(0x0A)
        try? outputHandle.write(contentsOf: data)
    }

    private static func duration(of url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        guard rate > 0 else { return nil }
        return Double(file.length) / rate
    }
}
