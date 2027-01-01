//
//  VoiceInputService.swift
//  KoK
//
//  听写和提问共用的识别入口。每一轮单独接收云端或系统识别器的回调。
//

import Foundation
import AVFoundation
import Speech
import Combine

/// 语音识别能力的抽象：ChatViewModel 依赖它，单元测试可以注入假的实现。
@MainActor
protocol VoiceRecognizing: AnyObject {
    var objectWillChange: ObservableObjectPublisher { get }
    var isRecording: Bool { get }
    var transcript: String { get }
    var errorMessage: String? { get }
    var audioLevel: CGFloat { get }
    var recordingDuration: TimeInterval { get }
    func start(localeIdentifier: String, contextualStrings: [String]) async throws
    @discardableResult func finish() async -> String
    func cancel()
}

/// 可选的识别语言。只列实测在这台机器上支持**离线**识别的：
/// zh-TW / ja-JP 等虽然能识别，但没有本地资源，要走网络。
enum VoiceLocale: String, CaseIterable, Identifiable {
    case chinese = "zh-CN"
    case english = "en-US"
    
    var id: String { rawValue }
    
    var title: String {
        switch self {
        case .chinese: return "中文（zh-CN）"
        case .english: return "English（en-US）"
        }
    }
}

@MainActor
final class VoiceInputService: ObservableObject {
    
    enum VoiceError: LocalizedError {
        case microphoneDenied
        case speechDenied
        case recognizerUnavailable(String)
        case audioEngineFailed(String)
        case noInputDevice
        
        var errorDescription: String? {
            switch self {
            case .microphoneDenied:
                return "没有麦克风权限：系统设置 ▸ 隐私与安全性 ▸ 麦克风，勾选 KoK"
            case .speechDenied:
                return "没有语音识别权限：系统设置 ▸ 隐私与安全性 ▸ 语音识别，勾选 KoK"
            case .recognizerUnavailable(let locale):
                return "暂时无法识别「\(locale)」，请稍后重试"
            case .audioEngineFailed(let detail):
                return "无法开始录音：\(detail)"
            case .noInputDevice:
                return "没有可用的麦克风"
            }
        }
    }
    
    @Published private(set) var isRecording = false
    @Published private(set) var transcript = ""
    /// SFSpeechRecognizer 在本地识别时会按停顿切段，只保留新一段的
    /// bestTranscription。这里分别保存已完成的段和当前段，界面始终显示全文。
    private var sfTranscriptAccumulator = VoiceTranscriptAccumulator()
    @Published private(set) var errorMessage: String?
    /// 0...1 的实时输入电平，只用来画「它在听」的音量条
    @Published private(set) var audioLevel: CGFloat = 0
    /// 上次发布电平的时间（限流用）
    private var lastLevelPublish = Date.distantPast
    
    /// 兜底：万一「松开」事件丢了，录音也不会一直开着
    static let maxRecordingSeconds: TimeInterval = 60
    
    /// 识别器的上下文提示词：不需要覆盖所有词，主要覆盖高频的英文技术词，
    /// 让「这个 API 的 error 怎么解」不被识别成完全不同的中文。
    static let builtInTerms: [String] = [
        "API", "API Key", "JSON", "HTTP", "HTTPS", "URL", "SDK", "CLI",
        "bug", "error", "log", "stack trace", "commit", "branch", "merge",
        "pull request", "PR", "issue", "token", "prompt", "model", "agent",
        "Swift", "SwiftUI", "Xcode", "macOS", "iOS", "Python", "JavaScript",
        "TypeScript", "Rust", "Go", "Java", "SQL", "Docker", "Git", "GitHub",
        "DeepSeek", "OpenAI", "ChatGPT", "Gemini", "Claude", "Qwen", "通义千问",
        "混元", "豆包", "智谱", "月之暗面", "Moonshot",
    ]
    
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var analyzerSession: SpeechAnalyzerSessionProtocol?
    private var tencentSession: TencentHyASRLiveSession?
    private var isTapInstalled = false
    private var isFinal = false
    private var startedAt: Date?
    // 释放按键和取消均可能发生在 await 中；旧引擎的回调不能落到新一轮。
    private var sessionID = UUID()

    private func checkSession(_ id: UUID) throws {
        guard sessionID == id else { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func receiveText(_ text: String, for id: UUID) {
        guard sessionID == id, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        transcript = text
    }

    private func receiveError(_ message: String, for id: UUID) {
        guard sessionID == id else { return }
        errorMessage = message
        isFinal = true
    }
    
    // MARK: - 权限
    
    static var microphoneAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
    
    static var speechAuthorized: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }
    
    static var needsPermission: Bool {
        !microphoneAuthorized || (requiresSpeechPermission && !speechAuthorized)
    }

    /// 腾讯云混元 ASR 只走麦克风；系统语音识别才需要「语音识别」授权。
    static var requiresSpeechPermission: Bool {
        VoiceRecognitionSettings.backend == .system
    }

    static func permissionGranted(microphone: Bool, speech: Bool) -> Bool {
        microphone && (speech || !requiresSpeechPermission)
    }
    
    /// 依次申请麦克风与语音识别权限（只在「还没问过」时真正申请，不跳系统设置）
    static func requestPermissions() async -> (microphone: Bool, speech: Bool) {
        await Permissions.requestVoice(includeSpeech: requiresSpeechPermission)
    }

    static var preferredVoiceEngineDescription: String {
        if #available(macOS 26.0, *), SpeechTranscriber.isAvailable {
            return "SpeechAnalyzer（macOS 26+，优先）"
        }
        return "SFSpeechRecognizer"
    }

    /// 提前准备 macOS 26 SpeechAnalyzer 的当前语言模型，降低首次听写冷启动。
    static func prewarmVoiceModel(localeIdentifier: String) {
        guard speechAuthorized else { return }
        guard #available(macOS 26.0, *) else { return }
        Task { @MainActor in
            await SpeechAnalyzerSupport.prewarm(identifier: localeIdentifier)
        }
    }
    
    // MARK: - 录音
    
    func start(localeIdentifier: String, contextualStrings: [String] = []) async throws {
        guard !isRecording else { return }
        try Task.checkCancellation()
        guard Self.microphoneAuthorized else { throw VoiceError.microphoneDenied }
        sessionID = UUID()
        let id = sessionID

        if VoiceRecognitionSettings.backend.sendsAudioToCloud {
            do {
                try await startWithCloudASR(contextualStrings: contextualStrings, id: id)
                return
            } catch {
                try checkSession(id)
                // 云端起不来就回落本机识别，保证「打开就能用」。
                // 握手阶段失败时还没有开始采集，所以不会丢音频；前提是语音识别权限已授权。
                guard Self.speechAuthorized else { throw error }
                Diagnostics.log("voice: 云端 ASR 启动失败，回落本机识别：\(error.localizedDescription)")
            }
        }

        guard Self.speechAuthorized else { throw VoiceError.speechDenied }
        // 即使是同一次听写，失败的云端会话也不能覆盖本地回退结果。
        sessionID = UUID()
        let localID = sessionID
        
        transcript = ""
        sfTranscriptAccumulator.reset()
        errorMessage = nil
        audioLevel = 0
        isFinal = false
        tencentSession?.cancel()
        tencentSession = nil
        analyzerSession?.cancel()
        analyzerSession = nil

        if #available(macOS 26.0, *) {
            if let locale = await SpeechAnalyzerSupport.installedLocale(identifier: localeIdentifier) {
                try checkSession(localID)
                let session = SpeechAnalyzerLiveSession()
                do {
                    try await session.start(
                        locale: locale,
                        contextualStrings: contextualStrings,
                        onTranscript: { [weak self] in self?.receiveText($0, for: localID) },
                        onAudioLevel: { [weak self] in if self?.sessionID == localID { self?.audioLevel = $0 } },
                        onError: { [weak self] in self?.receiveError($0, for: localID) }
                    )
                    try checkSession(localID)
                    analyzerSession = session
                    startedAt = Date()
                    isRecording = true
                    Diagnostics.log("voice: engine=SpeechAnalyzer locale=\(localeIdentifier)")
                    return
                } catch {
                    session.cancel()
                    try checkSession(localID)
                    Diagnostics.log("voice: SpeechAnalyzer 启动失败，回落 SFSpeechRecognizer：\(error.localizedDescription)")
                    errorMessage = nil
                }
            } else {
                // 语言模型还没装好：本次先用旧 API，后台准备下一次。
                Task { await SpeechAnalyzerSupport.prewarm(identifier: localeIdentifier) }
            }
        }

        try checkSession(localID)
        sessionID = UUID()
        try startWithSFSpeech(localeIdentifier: localeIdentifier, contextualStrings: contextualStrings)
        if Task.isCancelled {
            cancel()
            throw CancellationError()
        }
    }

    /// 腾讯云混元 ASR 3.0 实时 WebSocket 路径。
    /// 内置与自带腾讯云账号会走这条路径；录音会发给腾讯云。
    /// 「KoK 内置」向 api.openvoice.top 换短时签名 URL；「腾讯云」用本机填的凭证签名。
    private func startWithCloudASR(contextualStrings: [String], id: UUID) async throws {
        transcript = ""
        sfTranscriptAccumulator.reset()
        errorMessage = nil
        audioLevel = 0
        isFinal = false
        analyzerSession?.cancel()
        analyzerSession = nil
        tencentSession?.cancel()
        tencentSession = nil

        let hotwords = TencentHyASRHotwords.make(
            contextual: contextualStrings,
            builtIn: Self.builtInTerms
        )
        let url: URL
        switch VoiceRecognitionSettings.backend {
        case .tencentHyASR:
            guard let configuration = VoiceRecognitionSettings.tencentConfiguration else {
                throw TencentHyASRError.missingConfiguration
            }
            guard let signed = TencentHyASRSigner.makeURL(
                configuration: configuration,
                voiceID: UUID(),
                timestamp: Int(Date().timeIntervalSince1970),
                nonce: Int.random(in: 100_000_000...999_999_999),
                hotwordList: hotwords.isEmpty ? nil : hotwords
            ) else {
                throw TencentHyASRError.invalidConfiguration
            }
            url = signed
        case .builtinHyASR:
            url = try await TencentHyASRBuiltinSigner.signedURL(
                voiceID: UUID(),
                hotwordList: hotwords
            )
        case .system:
            throw TencentHyASRError.invalidConfiguration
        }
        try checkSession(id)

        let session = TencentHyASRLiveSession()
        do {
            try await session.start(
                url: url,
                onTranscript: { [weak self] in self?.receiveText($0, for: id) },
                onAudioLevel: { [weak self] in if self?.sessionID == id { self?.audioLevel = $0 } },
                onError: { [weak self] in self?.receiveError($0, for: id) }
            )
        } catch let error as TencentHyASRError {
            session.cancel()
            try checkSession(id)
            // 腾讯云换引擎名期间（Hy-ASR-3.0-preview → Hy-ASR）会短暂拒绝新名字。
            // 内置路径换旧引擎名再签一次重试，避免整条语音输入直接不可用。
            guard case .handshake(_, let message) = error,
                  message.lowercased().contains("engine_model_type"),
                  VoiceRecognitionSettings.backend == .builtinHyASR
            else { throw error }

            let legacyURL = try await TencentHyASRBuiltinSigner.signedURL(
                voiceID: UUID(),
                hotwordList: hotwords,
                engine: TencentHyASRSigner.legacyEngineModel
            )
            try checkSession(id)
            let retrySession = TencentHyASRLiveSession()
            do {
                try await retrySession.start(
                    url: legacyURL,
                    onTranscript: { [weak self] in self?.receiveText($0, for: id) },
                    onAudioLevel: { [weak self] in if self?.sessionID == id { self?.audioLevel = $0 } },
                    onError: { [weak self] in self?.receiveError($0, for: id) }
                )
            } catch {
                retrySession.cancel()
                throw error  // 抛原始错误：它更贴近真正的原因
            }
            if Task.isCancelled || sessionID != id {
                retrySession.cancel()
                throw CancellationError()
            }
            tencentSession = retrySession
            startedAt = Date()
            isRecording = true
            Diagnostics.log("voice: engine=TencentHyASR(legacy)")
            return
        } catch {
            session.cancel()
            throw error
        }
        if Task.isCancelled || sessionID != id {
            session.cancel()
            throw CancellationError()
        }
        tencentSession = session
        startedAt = Date()
        isRecording = true
        Diagnostics.log("voice: engine=TencentHyASR")
    }

    /// 旧系统 / SpeechAnalyzer 模型未就绪 / 启动失败时的回落路径。
    private func startWithSFSpeech(localeIdentifier: String, contextualStrings: [String]) throws {
        let id = sessionID
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)) else {
            throw VoiceError.recognizerUnavailable(localeIdentifier)
        }
        guard recognizer.isAvailable else {
            throw VoiceError.recognizerUnavailable(localeIdentifier)
        }
        
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        // 有离线资源就走本地，既快又不出网
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        // 中英混说时，把产品名/模型名/常见技术词喂给识别器，能少错一点
        request.contextualStrings = Self.builtInTerms + contextualStrings
        self.request = request
        
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0 else { throw VoiceError.noInputDevice }
        
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            // 电平限流：音频缓冲约每 46ms 一次，原样发布等于每秒二十多次
            // 整棵面板重建，波形动画永远播不完 —— 这是卡死的一个诱因。
            // 这里限到 ~12 次/秒，并忽略肉眼看不出的微小变化。
            let level = Self.level(from: buffer)
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == id, self.isRecording else { return }
                let now = Date()
                guard now.timeIntervalSince(self.lastLevelPublish) >= 0.08 else { return }
                let smoothed = self.audioLevel * 0.55 + level * 0.45
                guard abs(smoothed - self.audioLevel) > 0.015 else { return }
                self.lastLevelPublish = now
                self.audioLevel = smoothed
            }
        }
        isTapInstalled = true
        
        engine.prepare()
        do {
            try engine.start()
        } catch {
            teardownAudio()
            throw VoiceError.audioEngineFailed(error.localizedDescription)
        }
        
        sfTranscriptAccumulator.reset()
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == id else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    // macOS 15 的本地识别会在停顿 / 句子边界先给出带 metadata（且首段
                    // 置信度 > 0）的收尾段，再从头返回新一段的 partial；后者不能直接
                    // 覆盖已收尾的段。云端 / 累积式结果则仍以完整前缀到达。
                    let firstConfidence = result.bestTranscription.segments.first?.confidence ?? 0
                    let isFinalSegment = result.isFinal
                        || result.speechRecognitionMetadata != nil
                        || firstConfidence > 0
                    let merged = self.sfTranscriptAccumulator.accept(
                        text,
                        isFinalSegment: isFinalSegment
                    )
                    self.receiveText(merged, for: id)
                    if result.isFinal { self.isFinal = true }
                }
                if error != nil, !self.isFinal {
                    self.receiveError("系统语音识别中断，请检查麦克风后重试", for: id)
                }
            }
        }
        
        startedAt = Date()
        isRecording = true
        Diagnostics.log("voice: engine=SFSpeechRecognizer locale=\(localeIdentifier)")
    }
    
    /// 收尾时识别器可能因断线只返回空串。保留屏幕上已有的文字，交给用户确认。
    func finishSession(_ finish: () async -> String) async -> String {
        let id = sessionID
        let partial = transcript
        isRecording = false
        let result = await finish().trimmingCharacters(in: .whitespacesAndNewlines)
        guard id == sessionID, !Task.isCancelled else { return "" }
        sessionID = UUID()
        startedAt = nil
        audioLevel = 0
        if result.isEmpty || errorMessage != nil {
            let retained = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            let previous = partial.trimmingCharacters(in: .whitespacesAndNewlines)
            // 中断时终包有时仅含已稳定的前缀，不能吞掉用户已经看见的后半句。
            let candidate = result.isEmpty ? retained : result
            transcript = previous.hasPrefix(candidate) ? previous : candidate
            if !transcript.isEmpty, errorMessage == nil {
                errorMessage = "没有收到最终转写，已保留听到的内容"
            }
        } else {
            transcript = result
        }
        return transcript
    }

    /// 松开快捷键：停止录音，等最终转写。收尾期间保留会话引用，取消可立即关闭它。
    @discardableResult
    func finish() async -> String {
        guard isRecording else { return transcript }
        if let session = tencentSession {
            let result = await finishSession { await session.finish() }
            if tencentSession === session { tencentSession = nil }
            return result
        }

        if let session = analyzerSession {
            let result = await finishSession { await session.finish() }
            if analyzerSession === session { analyzerSession = nil }
            return result
        }

        let id = sessionID
        return await finishSession {
            teardownAudio()
            request?.endAudio()
            for _ in 0..<12 {
                if isFinal || id != sessionID || Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard id == sessionID else { return "" }
            task?.cancel()
            task = nil
            request = nil
            return sfTranscriptAccumulator.text
        }
    }
    
    func cancel() {
        sessionID = UUID()
        errorMessage = nil
        sfTranscriptAccumulator.reset()
        if let session = tencentSession {
            tencentSession = nil
            isRecording = false
            session.cancel()
            startedAt = nil
            audioLevel = 0
            transcript = ""
            return
        }
        if let session = analyzerSession {
            analyzerSession = nil
            isRecording = false
            session.cancel()
            startedAt = nil
            audioLevel = 0
            transcript = ""
            return
        }
        isRecording = false
        teardownAudio()
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        startedAt = nil
        transcript = ""
    }
    
    /// 已录了多久（用来把「刚过阈值就松手」识别成慢速点按）
    var recordingDuration: TimeInterval {
        guard let startedAt else { return 0 }
        return Date().timeIntervalSince(startedAt)
    }
    
    /// 录音超时（keyUp 丢失时的兜底判断）
    var isOverTimeLimit: Bool {
        guard let startedAt else { return false }
        return Date().timeIntervalSince(startedAt) > Self.maxRecordingSeconds
    }
    
    private func teardownAudio() {
        if engine.isRunning { engine.stop() }
        if isTapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            isTapInstalled = false
        }
        audioLevel = 0
    }
    
    #if DEBUG
    /// 只给离屏预览用：伪造一段转写和电平，不启动麦克风。
    func debugConfigure(transcript: String, level: CGFloat) {
        self.transcript = transcript
        self.audioLevel = level
    }
    #endif
    
    /// 把一小段 PCM 的 RMS 映射到 0...1，用来驱动音量条。
    nonisolated static func level(from buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let channel = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        
        var sum: Float = 0
        for index in 0..<count {
            let sample = channel[index]
            sum += sample * sample
        }
        
        let rms = sqrt(sum / Float(count))
        let decibels = 20 * log10(max(rms, 1e-7))
        // 安静说话大约 -45 dB，正常音量 -25...-10 dB
        let normalized = (decibels + 52) / 52
        return CGFloat(min(1, max(0, normalized)))
    }
}

extension VoiceInputService: VoiceRecognizing {}
