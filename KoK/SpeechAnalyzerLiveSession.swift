//
//  SpeechAnalyzerLiveSession.swift
//  KoK
//
//  macOS 26+ 的实时听写：AVAudioEngine → SpeechAnalyzer / SpeechTranscriber。
//  旧系统继续用 VoiceInputService 里的 SFSpeechRecognizer 路径。
//

import Foundation
import AVFoundation
import Speech

@MainActor
protocol SpeechAnalyzerSessionProtocol: AnyObject {
    func start(
        locale: Locale,
        contextualStrings: [String],
        onTranscript: @escaping (String) -> Void,
        onAudioLevel: @escaping (CGFloat) -> Void,
        onError: @escaping (String) -> Void
    ) async throws
    func finish() async -> String
    func cancel()
}

enum SpeechAnalyzerLiveError: LocalizedError {
    case unavailable
    case noAudioFormat
    case noInputDevice
    case audioEngine(String)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "SpeechAnalyzer 不可用"
        case .noAudioFormat:
            return "SpeechAnalyzer 没有可用的音频格式"
        case .noInputDevice:
            return "没有可用的麦克风"
        case .audioEngine(let detail):
            return "无法开始录音：\(detail)"
        }
    }
}

@available(macOS 26.0, *)
@MainActor
enum SpeechAnalyzerSupport {
    /// 只有语言模型已经安装时才返回 locale；没装时不要阻塞当前录音，回落到旧 API。
    static func installedLocale(identifier: String) async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        guard let locale = await SpeechTranscriber.supportedLocale(
            equivalentTo: Locale(identifier: identifier)
        ) else { return nil }

        let bcp = locale.identifier(.bcp47)
        let installed = await SpeechTranscriber.installedLocales
        guard installed.contains(where: { $0.identifier(.bcp47) == bcp }) else {
            return nil
        }
        return locale
    }

    /// 启动后/切语言后后台准备当前语言模型。已经在系统里就几乎是空操作。
    static func prewarm(identifier: String) async {
        guard SpeechTranscriber.isAvailable else { return }
        guard let locale = await SpeechTranscriber.supportedLocale(
            equivalentTo: Locale(identifier: identifier)
        ) else { return }

        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange]
        )
        if let installation = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try? await installation.downloadAndInstall()
        }

        // 提前把模型准备好，降低第一次按下听写时的冷启动。
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        if let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) {
            try? await analyzer.prepareToAnalyze(in: format)
        }
        await analyzer.cancelAndFinishNow()
    }
}

@available(macOS 26.0, *)
@MainActor
final class SpeechAnalyzerLiveSession: SpeechAnalyzerSessionProtocol {
    private let engine = AVAudioEngine()
    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var resultTask: Task<Void, Never>?
    private var inputBuilder: AsyncStream<AnalyzerInput>.Continuation?
    private var isTapInstalled = false
    private var isActive = false

    private var resultsFinished = false
    private var finalizedText = ""
    private var volatileText = ""

    private var onTranscript: ((String) -> Void)?
    private var onAudioLevel: ((CGFloat) -> Void)?
    private var onError: ((String) -> Void)?

    private var lastLevelPublish = Date.distantPast
    private var currentLevel: CGFloat = 0

    func start(
        locale: Locale,
        contextualStrings: [String],
        onTranscript: @escaping (String) -> Void,
        onAudioLevel: @escaping (CGFloat) -> Void,
        onError: @escaping (String) -> Void
    ) async throws {
        self.onTranscript = onTranscript
        self.onAudioLevel = onAudioLevel
        self.onError = onError
        finalizedText = ""
        volatileText = ""
        resultsFinished = false
        currentLevel = 0
        lastLevelPublish = .distantPast

        // fastResults 是实时文字能及时显示的关键：只用 volatileResults 时，
        // 本机实测会在整段话快说完时才成批吐出结果。
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: [.audioTimeRange]
        )
        self.transcriber = transcriber

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer

        let context = AnalysisContext()
        context.contextualStrings[.general] = VoiceInputService.builtInTerms + contextualStrings
        try await analyzer.setContext(context)

        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw SpeechAnalyzerLiveError.noAudioFormat
        }

        let (inputSequence, builder) = AsyncStream<AnalyzerInput>.makeStream()
        inputBuilder = builder

        resultTask = Task.detached(priority: .high) { [weak self, transcriber] in
            do {
                for try await result in transcriber.results {
                    let chunk = String(result.text.characters)
                    let isFinal = result.isFinal
                    await self?.acceptResult(chunk: chunk, isFinal: isFinal)
                }
                await self?.markResultsFinished()
            } catch {
                await self?.markResultsFailed(error.localizedDescription)
            }
        }

        try await analyzer.start(inputSequence: inputSequence)
        try Task.checkCancellation()

        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.channelCount > 0 else {
            throw SpeechAnalyzerLiveError.noInputDevice
        }

        let converter = SpeechAnalyzerBufferConverter()
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            if let converted = try? converter.convertBuffer(buffer, to: analyzerFormat) {
                builder.yield(AnalyzerInput(buffer: converted))
            }

            let level = VoiceInputService.level(from: buffer)
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                let now = Date()
                guard now.timeIntervalSince(self.lastLevelPublish) >= 0.08 else { return }
                let smoothed = self.currentLevel * 0.55 + level * 0.45
                guard abs(smoothed - self.currentLevel) > 0.015 else { return }
                self.currentLevel = smoothed
                self.lastLevelPublish = now
                self.onAudioLevel?(smoothed)
            }
        }
        isTapInstalled = true

        engine.prepare()
        do {
            try engine.start()
        } catch {
            await cancelAfterFailedStart()
            throw SpeechAnalyzerLiveError.audioEngine(error.localizedDescription)
        }

        isActive = true
    }

    private func acceptResult(chunk: String, isFinal: Bool) {
        if isFinal {
            finalizedText += chunk
            volatileText = ""
        } else {
            volatileText = chunk
        }
        onTranscript?(finalizedText + volatileText)
    }

    private func markResultsFinished() {
        resultsFinished = true
    }

    private func markResultsFailed(_ message: String) {
        resultsFinished = true
        onError?(message)
    }

    func finish() async -> String {
        isActive = false
        stopAudio()
        inputBuilder?.finish()
        inputBuilder = nil

        if let analyzer {
            do {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                if !Task.isCancelled { onError?("系统语音识别中断，请检查转写内容") }
            }
        }

        // 和旧路径一样，最多再等 0.6 秒拿最后一个 final 结果。
        for _ in 0..<12 {
            if resultsFinished || Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        if !resultsFinished, let analyzer {
            if !Task.isCancelled { onError?("系统语音识别收尾超时，请检查转写内容") }
            await analyzer.cancelAndFinishNow()
        }

        resultTask?.cancel()
        resultTask = nil
        analyzer = nil
        transcriber = nil
        currentLevel = 0
        onAudioLevel?(0)

        let text = (finalizedText + volatileText).trimmingCharacters(in: .whitespacesAndNewlines)
        onTranscript?(text)
        return text
    }

    func cancel() {
        onTranscript = nil
        onError = nil
        isActive = false
        stopAudio()
        inputBuilder?.finish()
        inputBuilder = nil
        resultTask?.cancel()
        resultTask = nil
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        analyzer = nil
        transcriber = nil
        currentLevel = 0
        onAudioLevel?(0)
    }

    private func stopAudio() {
        if engine.isRunning {
            engine.stop()
        }
        if isTapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            isTapInstalled = false
        }
    }

    private func cancelAfterFailedStart() async {
        isActive = false
        stopAudio()
        inputBuilder?.finish()
        inputBuilder = nil
        resultTask?.cancel()
        resultTask = nil
        if let analyzer {
            await analyzer.cancelAndFinishNow()
        }
        analyzer = nil
        transcriber = nil
    }
}

/// 逐块把麦克风 PCM 转成 SpeechAnalyzer 需要的格式。
private final class SpeechAnalyzerBufferConverter: @unchecked Sendable {
    enum ConversionError: Error {
        case failedToCreateConverter
        case failedToCreateBuffer
        case conversionFailed(NSError?)
    }

    private var converter: AVAudioConverter?

    func convertBuffer(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let inputFormat = buffer.format
        guard inputFormat != format else { return buffer }

        if converter == nil || converter?.outputFormat != format {
            converter = AVAudioConverter(from: inputFormat, to: format)
            converter?.primeMethod = .none
        }

        guard let converter else { throw ConversionError.failedToCreateConverter }

        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let frameCapacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up))
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: frameCapacity) else {
            throw ConversionError.failedToCreateBuffer
        }

        var nsError: NSError?
        var consumed = false
        let status = converter.convert(to: output, error: &nsError) { _, statusPointer in
            defer { consumed = true }
            statusPointer.pointee = consumed ? .noDataNow : .haveData
            return consumed ? nil : buffer
        }
        guard status != .error else {
            throw ConversionError.conversionFailed(nsError)
        }
        return output
    }
}
