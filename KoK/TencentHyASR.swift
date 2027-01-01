//
//  TencentHyASR.swift
//  KoK
//
//  腾讯云语音识别的混元实时 ASR（WebSocket，engine_model_type=Hy-ASR）。
//
//  和 Apple 的 SpeechAnalyzer 一样是边说边出字：连接成功后按 200ms 一包
//  发送 16k 单声道 PCM，服务端用 slice_type=1 回非稳态结果、slice_type=2
//  回稳态结果，发 {"type":"end"} 后等 final=1。
//
//  内置服务和自带腾讯云账号均使用此路径。系统识别不经过此模块。
//

import AVFoundation
import CryptoKit
import Foundation
import Synchronization

// MARK: - 设置

enum VoiceRecognitionBackend: String, CaseIterable, Identifiable {
    case system
    case builtinHyASR = "builtin_hy_asr"
    case tencentHyASR = "hy_asr"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "系统（本机）"
        case .builtinHyASR: return "KoK 内置"
        case .tencentHyASR: return "腾讯云语音识别（你的账号）"
        }
    }

    /// 选腾讯云时录音必须出网；设置页和 README 都要明确这件事。
    var sendsAudioToCloud: Bool { self != .system }
}

struct TencentHyASRConfiguration: Equatable {
    let appID: String
    let secretID: String
    let secretKey: String

    var isComplete: Bool {
        !appID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !secretID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !secretKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum VoiceRecognitionSettings {
    static let backendKey = "voice_recognition_backend"
    static let tencentAppIDKey = "voice_tencent_appid"
    static let tencentSecretIDKey = "voice_tencent_secret_id"
    static let tencentSecretKeyKey = "voice_tencent_secret_key"

    static var backend: VoiceRecognitionBackend {
        VoiceRecognitionBackend(rawValue: UserDefaults.standard.string(forKey: backendKey) ?? "") ?? .builtinHyASR
    }

    /// nil = 还没填完整。选 Hy-ASR 但没有配置时，语音启动会给出明确错误。
    ///
    /// 凭据走安全存储；旧版本写在 UserDefaults 里的明文会在第一次读取时迁移。
    static var tencentConfiguration: TencentHyASRConfiguration? {
        let credentials = SecureCredentials.shared
        let config = TencentHyASRConfiguration(
            appID: credentials.value(for: CredentialAccount.tencentAppID, legacyKey: tencentAppIDKey) ?? "",
            secretID: credentials.value(for: CredentialAccount.tencentSecretID, legacyKey: tencentSecretIDKey) ?? "",
            secretKey: credentials.value(for: CredentialAccount.tencentSecretKey, legacyKey: tencentSecretKeyKey) ?? ""
        )
        return config.isComplete ? config : nil
    }

    /// 设置页写凭据的唯一入口：写安全存储，并清掉旧明文。
    static func setTencentConfiguration(appID: String, secretID: String, secretKey: String) {
        let credentials = SecureCredentials.shared
        credentials.setValue(appID, for: CredentialAccount.tencentAppID, legacyKey: tencentAppIDKey)
        credentials.setValue(secretID, for: CredentialAccount.tencentSecretID, legacyKey: tencentSecretIDKey)
        credentials.setValue(secretKey, for: CredentialAccount.tencentSecretKey, legacyKey: tencentSecretKeyKey)
    }
}

// MARK: - 错误

enum TencentHyASRError: LocalizedError {
    case missingConfiguration
    case invalidConfiguration
    case connectionFailed(String)
    case handshake(code: Int, message: String)
    case builtinSign(String)
    case timeout
    case noAudioFormat
    case noInputDevice
    case audioEngine(String)

    var errorDescription: String? {
        switch self {
        case .missingConfiguration:
            return "还没有配置腾讯云语音识别：请在「设置 ▸ 语音 ▸ 识别服务」填写 AppID、SecretID 和 SecretKey"
        case .invalidConfiguration:
            return "腾讯云语音识别配置不完整，请检查 AppID、SecretID 和 SecretKey"
        case .connectionFailed(let detail):
            return "连不上腾讯云语音识别：\(detail)"
        case .handshake(let code, let message):
            return Self.handshakeMessage(code: code, message: message)
        case .builtinSign(let message):
            return message
        case .timeout:
            return "腾讯云语音识别没有响应，请稍后重试"
        case .noAudioFormat:
            return "没有可用的音频格式"
        case .noInputDevice:
            return "没有可用的麦克风"
        case .audioEngine(let detail):
            return "无法开始录音：\(detail)"
        }
    }

    /// 把腾讯云 WebSocket 握手/识别错误码翻成用户能行动的话。
    static func handshakeMessage(code: Int, message: String) -> String {
        // 腾讯云换引擎名期间会短暂拒绝某个 engine_model_type，这句话对用户没有意义。
        if message.lowercased().contains("engine_model_type") {
            return "腾讯云拒绝了这次连接：云端语音识别只对境内网络开放。请关掉 VPN / 代理（或把 asr.cloud.tencent.com 设为直连）后重试；也可以在「设置 ▸ 语音 ▸ 识别服务」切到「系统（本机）」"
        }
        switch code {
        case 4001:
            return "腾讯云语音识别参数不合法：\(message)"
        case 4002:
            return "腾讯云语音识别未授权：请主账号给当前子账号授予 QcloudASRFullAccess"
        case 4003:
            return "腾讯云语音识别服务未开通，请先在控制台开通"
        case 4004:
            return "腾讯云语音识别资源包或后付费未开通，请到控制台开通后付费或购买资源包"
        case 4005:
            return "腾讯云账号已欠费，语音识别已停服"
        case 4006:
            return "腾讯云语音识别并发超限，请稍后重试"
        case 4007:
            return "腾讯云语音识别无法解码上传的音频"
        case 4008:
            return "腾讯云语音识别等待音频超时，请重试"
        case 4009:
            return "腾讯云语音识别连接已断开，请重试"
        case 5000...5002:
            return "腾讯云语音识别服务暂时不可用，请重试"
        default:
            return "腾讯云语音识别失败（\(code)）：\(message)"
        }
    }
}

// MARK: - 签名 URL

/// 腾讯云 ASR 专用会话：**不走系统代理**。
///
/// 混元 ASR 只对境内出口开放：实测同一个签名 URL，直连（出口 CN）握手返回 `code:0`，
/// 走系统代理（出口 HK）返回 `4001 参数不合法 (Not support [engine_model_type: Hy-ASR])`。
/// `URLSession.shared` 默认会跟随系统代理，所以这里必须显式清空代理字典，
/// 否则只要用户开着 VPN / 代理，语音输入就会整体不可用。
enum TencentHyASRNetwork {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()
}

/// 腾讯云实时语音识别 WebSocket 的签名。
///
/// 文档要求：除 signature 外的参数按名字典序排序，拼成
/// `asr.cloud.tencent.com/asr/v2/<appid>?<参数>`，用 SecretKey 做 HMAC-SHA1，
/// 再 Base64 + URL 编码。签名原文里的参数值不编码，实际请求的 query 要编码。
enum TencentHyASRSigner {
    static let host = "asr.cloud.tencent.com"
    nonisolated static let engineModel = "Hy-ASR"
    /// 腾讯云 2026-12-14 改名前的引擎名；新名字被拒时用它重试一次。
    static let legacyEngineModel = "Hy-ASR-3.0-preview"
    static let urlLifetime: TimeInterval = 3600

    static func makeURL(
        configuration: TencentHyASRConfiguration,
        voiceID: UUID,
        timestamp: Int,
        nonce: Int,
        hotwordList: String? = nil
    ) -> URL? {
        let appID = configuration.appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretID = configuration.secretID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretKey = configuration.secretKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appID.isEmpty, !secretID.isEmpty, !secretKey.isEmpty else { return nil }

        var params: [(String, String)] = [
            ("engine_model_type", engineModel),
            ("expired", String(timestamp + Int(urlLifetime))),
            ("needvad", "1"),
            ("nonce", String(nonce)),
            ("secretid", secretID),
            ("timestamp", String(timestamp)),
            ("voice_format", "1"),              // 1 = PCM；我们发送 16k/16bit/单声道
            ("voice_id", voiceID.uuidString),
        ]
        if let hotwordList, !hotwordList.isEmpty {
            params.append(("hotword_list", hotwordList))
        }
        params.sort { $0.0 < $1.0 }

        let canonicalQuery = params.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        let signingText = "\(host)/asr/v2/\(appID)?\(canonicalQuery)"
        let key = SymmetricKey(data: Data(secretKey.utf8))
        let code = HMAC<Insecure.SHA1>.authenticationCode(for: Data(signingText.utf8), using: key)
        let signature = Data(code).base64EncodedString()

        let query = params.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
            + "&signature=\(encode(signature))"
        return URL(string: "wss://\(host)/asr/v2/\(appID)?\(query)")
    }

    /// RFC 3986 unreserved：比 URLQueryAllowed 更严格，确保 signature 里的 + / = 以及
    /// 热词里的 | 、逗号和中文都被编码。签名原文仍用未编码的值计算。
    private static let queryValueAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? value
    }
}

// MARK: - KoK 内置签名

/// 给朋友用的「开箱即用」路径：客户端不拿腾讯云密钥，只拿安装 UUID 向
/// KoK 内置服务换一个短时有效的已签名 WebSocket URL。服务器只签名，不接触录音。
enum TencentHyASRBuiltinSigner {
    private struct Response: Decodable {
        let url: String
    }

    private struct ErrorEnvelope: Decodable {
        struct Detail: Decodable {
            let message: String
        }
        let error: Detail
    }

    static func signedURL(
        voiceID: UUID,
        hotwordList: String,
        engine: String = TencentHyASRSigner.engineModel
    ) async throws -> URL {
        guard let endpoint = URL(string: KOKBuiltinService.asrSignEndpoint) else {
            throw TencentHyASRError.builtinSign("KoK 内置语音识别的签名地址无效")
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(KOKBuiltinService.installID())", forHTTPHeaderField: "Authorization")

        var payload: [String: String] = [
            "voice_id": voiceID.uuidString,
            "engine": engine,
        ]
        if !hotwordList.isEmpty { payload["hotword_list"] = hotwordList }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, response) = try await TencentHyASRNetwork.session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw TencentHyASRError.builtinSign("KoK 内置语音识别签名失败：没有收到响应")
            }
            guard (200..<300).contains(http.statusCode) else {
                let detail = try? JSONDecoder().decode(ErrorEnvelope.self, from: data).error.message
                throw TencentHyASRError.builtinSign(
                    detail ?? "KoK 内置语音识别暂时不可用（\(http.statusCode)）"
                )
            }
            guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
                  let url = URL(string: decoded.url),
                  url.scheme == "wss",
                  url.host == TencentHyASRSigner.host
            else {
                throw TencentHyASRError.builtinSign("KoK 内置语音识别返回的签名地址无效")
            }
            return url
        } catch let error as TencentHyASRError {
            throw error
        } catch {
            throw TencentHyASRError.builtinSign("KoK 内置语音识别连不上：\(error.localizedDescription)")
        }
    }
}

// MARK: - 热词

enum TencentHyASRHotwords {
    static let maximumCount = 128

    /// 把现有语音词典 / 引擎名（contextualStrings）和内置技术词转成
    /// `热词|权重` 列表。文档限制：热词不能含空格，单个最多 30 字符，
    /// 一次最多 128 个。
    ///
    /// 自定义词（用户词典、模型名）给 8，内置词给 3：实测给「王小明」「深言科技」
    /// 加 8 后，非稳态结果会落到正确写法；不把大量内置词都提到 11，避免
    /// 超级热词过多反而影响整体字准率。
    static func make(contextual: [String], builtIn: [String]) -> String {
        var seen = Set<String>()
        var entries: [String] = []

        func add(_ rawTerm: String, weight: Int) {
            let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, term.count <= 30 else { return }
            guard !term.contains(where: \.isWhitespace) else { return }
            guard !term.contains("|"), !term.contains(",") else { return }
            guard seen.insert(term.lowercased()).inserted else { return }
            entries.append("\(term)|\(weight)")
        }

        for term in contextual { add(term, weight: 8) }
        for term in builtIn { add(term, weight: 3) }
        return entries.prefix(maximumCount).map(\.self).joined(separator: ",")
    }
}

// MARK: - 流式结果合并

/// 腾讯云返回的是「一段话」的当前文本，而不是累计全文：
/// `slice_type=1` 时同 index 的文字会变，`slice_type=2` 时定稿；
/// index 逐句递增。用 index 保存每段最新结果，按 index 拼成全文。
struct TencentHyASRTranscriptAccumulator: Equatable {
    private var segments: [Int: String] = [:]

    var text: String {
        segments.keys.sorted().compactMap { segments[$0] }.joined()
    }

    /// `sliceType == nil` 表示只用了 index/text 的兜底路径（测试或旧格式）。
    @discardableResult
    mutating func accept(index: Int, text: String, sliceType: Int?) -> String {
        guard sliceType != 0 || !text.isEmpty else { return self.text }
        if !text.isEmpty || sliceType == 2 {
            segments[index] = text
        }
        return self.text
    }

    mutating func reset() {
        segments.removeAll()
    }
}

// MARK: - 有序发送

/// tap 收到的音频必须先入队，不能把每帧各自派发到主线程，松手时队尾可能还没执行。
/// 只在本地转换、入队和封口时同步。分包与网络等待由唯一的发送任务负责。
nonisolated final class TencentHyASRAudioQueue: Sendable {
    enum Packet: Equatable, Sendable {
        case audio(Data)
        case end
    }

    private enum State { case recording, finished, cancelled }
    private let state = Mutex(State.recording)
    private let pcm = AsyncStream<Data>.makeStream()

    func append(_ convert: () -> Data?) {
        state.withLock { state in
            guard state == .recording, let data = convert(), !data.isEmpty else { return }
            pcm.continuation.yield(data)
        }
    }

    func finish() {
        state.withLock { state in
            guard state == .recording else { return }
            state = .finished
            pcm.continuation.finish()
        }
    }

    func cancel() {
        state.withLock { state in
            state = .cancelled
            pcm.continuation.finish()
        }
    }

    private var canSend: Bool {
        !Task.isCancelled && state.withLock { $0 != .cancelled }
    }

    func drain(_ send: (Packet) async throws -> Void) async rethrows {
        let packetBytes = 6400 // 200 ms × 16 kHz × 16 bit，单声道
        var pending = Data()
        for await data in pcm.stream {
            guard canSend else { return }
            pending.append(data)
            while pending.count >= packetBytes {
                guard canSend else { return }
                try await send(.audio(pending.prefix(packetBytes)))
                pending.removeFirst(packetBytes)
            }
        }
        guard canSend else { return }
        if !pending.isEmpty { try await send(.audio(pending)) }
        guard canSend else { return }
        try await send(.end)
    }
}

/// final 可能早于 finish 到达。已经完成的流可直接返回，等待中的流由服务端消息即时唤醒。
@MainActor
final class TencentHyASRCompletion {
    private let signal = AsyncStream<Void>.makeStream()
    private(set) var isDone = false

    func complete() {
        isDone = true
        signal.continuation.finish()
    }

    func wait(seconds: TimeInterval) async {
        guard !isDone else { return }
        _ = await VoiceRecoveryPolicy.runWithDeadline(seconds: seconds) { [stream = signal.stream] in
            var iterator = stream.makeAsyncIterator()
            _ = await iterator.next()
        }
    }
}

// MARK: - 实时会话

@MainActor
final class TencentHyASRLiveSession {
    private let engine = AVAudioEngine()
    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var outboundTask: Task<Void, Never>?
    private var audio = TencentHyASRAudioQueue()
    private var completion = TencentHyASRCompletion()
    private var isTapInstalled = false
    private var isFinishing = false
    private var accumulator = TencentHyASRTranscriptAccumulator()
    private var transcript = ""
    private var lastLevelPublish = Date.distantPast
    private var currentLevel: CGFloat = 0
    private var handshakeTimedOut = false

    private var onTranscript: ((String) -> Void)?
    private var onAudioLevel: ((CGFloat) -> Void)?
    private var onError: ((String) -> Void)?

    /// 必须先 await 完握手（code=0）再开始采集；调用方此时已经拿到麦克风权限。
    func start(
        url: URL,
        onTranscript: @escaping (String) -> Void,
        onAudioLevel: @escaping (CGFloat) -> Void,
        onError: @escaping (String) -> Void
    ) async throws {
        self.onTranscript = onTranscript
        self.onAudioLevel = onAudioLevel
        self.onError = onError
        accumulator.reset()
        transcript = ""
        audio = TencentHyASRAudioQueue()
        completion = TencentHyASRCompletion()
        isFinishing = false
        handshakeTimedOut = false
        currentLevel = 0
        lastLevelPublish = .distantPast

        let socket = TencentHyASRNetwork.session.webSocketTask(with: url)
        self.socket = socket
        socket.resume()

        // 让音频格式准备和连接握手重叠。未确认握手前不启动麦克风，也不发送音频。
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else {
            cleanup()
            throw TencentHyASRError.noInputDevice
        }
        let converter = TencentHyASRPCM16Converter()
        let first = try await receiveHandshake(socket)
        try Task.checkCancellation()
        guard let object = try? JSONSerialization.jsonObject(with: Data(first.utf8)) as? [String: Any] else {
            throw TencentHyASRError.connectionFailed("握手返回了无法解析的数据")
        }
        let code = (object["code"] as? NSNumber)?.intValue ?? -1
        if code != 0 {
            let message = object["message"] as? String ?? "未知错误"
            socket.cancel(with: .normalClosure, reason: nil)
            self.socket = nil
            throw TencentHyASRError.handshake(code: code, message: message)
        }

        startOutbound(socket)

        // 握手期间有可能换了输入设备。绝不能用失效的格式安装 tap。
        let currentFormat = inputNode.outputFormat(forBus: 0)
        guard currentFormat.channelCount > 0, currentFormat.sampleRate > 0 else {
            cleanup()
            throw TencentHyASRError.noInputDevice
        }
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: currentFormat) { @Sendable [weak self, audio] buffer, _ in
            audio.append { converter.convert(buffer) }
            let level = VoiceInputService.level(from: buffer)
            Task { @MainActor [weak self] in
                guard let self, self.isTapInstalled, self.audio === audio else { return }
                self.publishLevel(level)
            }
        }
        isTapInstalled = true
        receiveTask = Task { @MainActor [weak self] in
            await self?.receiveLoop()
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            cleanup()
            throw TencentHyASRError.audioEngine(error.localizedDescription)
        }
    }

    /// 松手：把不足 200ms 的尾巴也发掉，发 end，等 final。最多等 3 秒。
    func finish() async -> String {
        guard !Task.isCancelled else { cancel(); return "" }
        guard !isFinishing else { return transcript }
        isFinishing = true
        stopAudio()
        audio.finish()
        await completion.wait(seconds: 3)
        guard !Task.isCancelled else { cancel(); return "" }
        if !completion.isDone {
            onError?("腾讯云语音识别收尾超时，已使用已经收到的文字")
        }

        close()
        let result = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        onTranscript?(result)
        return result
    }

    func cancel() {
        isFinishing = true
        completion.complete()
        transcript = ""
        onTranscript = nil
        onAudioLevel = nil
        onError = nil
        close()
        stopAudio()
    }

    // MARK: 音频

    private func publishLevel(_ level: CGFloat) {
        let now = Date()
        guard now.timeIntervalSince(lastLevelPublish) >= 0.08 else { return }
        let smoothed = currentLevel * 0.55 + level * 0.45
        guard abs(smoothed - currentLevel) > 0.015 else { return }
        currentLevel = smoothed
        lastLevelPublish = now
        onAudioLevel?(smoothed)
    }

    private func stopAudio() {
        if engine.isRunning { engine.stop() }
        if isTapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            isTapInstalled = false
        }
        currentLevel = 0
        onAudioLevel?(0)
    }

    // MARK: 网络

    private func startOutbound(_ socket: URLSessionWebSocketTask) {
        outboundTask = Task.detached(priority: .userInitiated) { [weak self, audio] in
            do {
                try await audio.drain { packet in
                    switch packet {
                    case .audio(let data): try await socket.send(.data(data))
                    case .end: try await socket.send(.string("{\"type\":\"end\"}"))
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                await self?.fail("发送音频到腾讯云失败：\(error.localizedDescription)")
            }
        }
    }

    private func receiveHandshake(_ socket: URLSessionWebSocketTask) async throws -> String {
        let guardTask = Task { @MainActor [weak self, weak socket] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, let self, let socket else { return }
            self.handshakeTimedOut = true
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer { guardTask.cancel() }
        do {
            let message = try await socket.receive()
            guard case .string(let text) = message else {
                throw TencentHyASRError.connectionFailed("握手返回了二进制数据")
            }
            return text
        } catch {
            if handshakeTimedOut { throw TencentHyASRError.timeout }
            if Task.isCancelled { throw CancellationError() }
            throw TencentHyASRError.connectionFailed(error.localizedDescription)
        }
    }

    private func receiveLoop() async {
        while !Task.isCancelled, !completion.isDone {
            guard let socket else { return }
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await socket.receive()
            } catch {
                if !Task.isCancelled, !completion.isDone {
                    fail("腾讯云语音识别连接中断：\(error.localizedDescription)")
                }
                return
            }
            guard !Task.isCancelled else { return }
            guard case .string(let text) = message else { continue }
            handleServerMessage(text)
        }
    }

    private func handleServerMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }

        if let code = (object["code"] as? NSNumber)?.intValue, code != 0 {
            let message = object["message"] as? String ?? "未知错误"
            fail(TencentHyASRError.handshakeMessage(code: code, message: message))
            return
        }

        if let result = object["result"] as? [String: Any] {
            let index = (result["index"] as? NSNumber)?.intValue ?? 0
            let text = result["voice_text_str"] as? String ?? ""
            let slice = (result["slice_type"] as? NSNumber)?.intValue
            let merged = accumulator.accept(index: index, text: text, sliceType: slice)
            if merged != transcript {
                transcript = merged
                onTranscript?(merged)
            }
        }

        if (object["final"] as? NSNumber)?.intValue == 1 {
            completion.complete()
        }
    }

    private func fail(_ message: String) {
        guard !Task.isCancelled, !completion.isDone else { return }
        completion.complete()
        onError?(message)
        // 已经无法拿到后续识别结果，及时释放麦克风并保留此前的转写。
        stopAudio()
        close()
    }

    private func close(code: URLSessionWebSocketTask.CloseCode = .normalClosure) {
        receiveTask?.cancel()
        receiveTask = nil
        outboundTask?.cancel()
        outboundTask = nil
        audio.cancel()
        socket?.cancel(with: code, reason: nil)
        socket = nil
    }

    private func cleanup() {
        close(code: .goingAway)
        stopAudio()
    }
}

// MARK: - PCM 转换

/// 输入：麦克风的任意采样率 PCM；输出：腾讯云要求的 16k、16bit、单声道、小端。
nonisolated final class TencentHyASRPCM16Converter: @unchecked Sendable {
    private let targetFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?

    init() {
        targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        )
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        guard let targetFormat else { return nil }
        if converter == nil || converterInputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
            converter?.primeMethod = .none
            converterInputFormat = buffer.format
        }
        guard let converter else { return nil }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }

        var nsError: NSError?
        var offset: AVAudioFrameCount = 0
        // AVAudioConverter 同步回调取样；输入只在本次 tap 内只读，不跨任务持有。
        nonisolated(unsafe) let source = buffer
        let status = converter.convert(to: output, error: &nsError) { requested, statusPointer in
            // AVAudioConverter 不会一次吃完整块（实测 48k→16k 会先要 4096 帧，
            // 再要 752 帧）；必须按它要的帧数切一块给它，否则尾部的帧会被丢掉。
            let remaining = source.frameLength - offset
            if remaining <= 0 {
                statusPointer.pointee = .noDataNow
                return nil
            }
            let count = min(requested, remaining)
            guard let chunk = Self.copySlice(from: source, offset: offset, count: count) else {
                statusPointer.pointee = .noDataNow
                return nil
            }
            offset += count
            statusPointer.pointee = .haveData
            return chunk
        }
        guard status != .error, output.frameLength > 0, let pointer = output.int16ChannelData?[0] else {
            return nil
        }
        return Data(bytes: pointer, count: Int(output.frameLength) * MemoryLayout<Int16>.size)
    }

    private static func copySlice(
        from buffer: AVAudioPCMBuffer,
        offset: AVAudioFrameCount,
        count: AVAudioFrameCount
    ) -> AVAudioPCMBuffer? {
        guard let chunk = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: count) else { return nil }
        chunk.frameLength = count
        let sourceList = UnsafeMutableAudioBufferListPointer(
            UnsafeMutablePointer(mutating: buffer.audioBufferList)
        )
        let destinationList = UnsafeMutableAudioBufferListPointer(chunk.mutableAudioBufferList)
        guard sourceList.count == destinationList.count, buffer.frameLength > 0 else { return nil }

        for index in 0..<sourceList.count {
            let source = sourceList[index]
            guard let sourceData = source.mData else { return nil }
            let bytesPerFrame = Int(source.mDataByteSize) / Int(buffer.frameLength)
            let byteCount = Int(count) * bytesPerFrame
            guard let destinationData = destinationList[index].mData else { return nil }
            destinationList[index].mDataByteSize = UInt32(byteCount)
            memcpy(destinationData, sourceData.advanced(by: Int(offset) * bytesPerFrame), byteCount)
        }
        return chunk
    }
}
