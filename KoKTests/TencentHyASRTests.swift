//
//  TencentHyASRTests.swift
//  KoKTests
//
//  腾讯云混元实时 ASR 的离线部分：签名 URL、热词格式、流式片段合并、
//  错误码翻译。不发网络请求、不调用麦克风。
//

import XCTest
import AVFoundation

@MainActor
final class TencentHyASRTests: XCTestCase {

    private let configuration = TencentHyASRConfiguration(
        appID: "1250000000",
        secretID: "AKIDtest",
        secretKey: "secret"
    )

    private let voiceID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!

    // MARK: 签名

    func testSignedURLMatchesKnownVector() throws {
        let url = try XCTUnwrap(TencentHyASRSigner.makeURL(
            configuration: configuration,
            voiceID: voiceID,
            timestamp: 1_700_000_000,
            nonce: 123_456_789,
            hotwordList: "腾讯云|8,ASR|3"
        ))
        let expected = "wss://asr.cloud.tencent.com/asr/v2/1250000000?engine_model_type=Hy-ASR&expired=1700003600&hotword_list=%E8%85%BE%E8%AE%AF%E4%BA%91%7C8%2CASR%7C3&needvad=1&nonce=123456789&secretid=AKIDtest&timestamp=1700000000&voice_format=1&voice_id=11111111-1111-1111-1111-111111111111&signature=YDqQJdtrtvMVUn3RhQEZV2mfjdA%3D"
        XCTAssertEqual(url.absoluteString, expected)
    }

    func testSignerRequiresCompleteConfiguration() {
        let incomplete = TencentHyASRConfiguration(appID: "1250000000", secretID: "", secretKey: "secret")
        XCTAssertNil(TencentHyASRSigner.makeURL(
            configuration: incomplete,
            voiceID: voiceID,
            timestamp: 1_700_000_000,
            nonce: 123_456_789
        ))
    }

    // MARK: 热词

    func testHotwordsSkipSpacesDuplicatesAndKeepUserTermsFirst() {
        let hotwords = TencentHyASRHotwords.make(
            contextual: ["王小明", "API Key", "王小明", "深言科技"],
            builtIn: ["API", "API Key", "SenseVoice"]
        )
        XCTAssertEqual(hotwords, "王小明|8,深言科技|8,API|3,SenseVoice|3")
    }

    func testHotwordsAreCappedAt128() {
        let contextual = (0..<200).map { "term\($0)" }
        let hotwords = TencentHyASRHotwords.make(contextual: contextual, builtIn: [])
        XCTAssertEqual(hotwords.split(separator: ",").count, 128)
    }

    // MARK: 流式结果

    func testAccumulatorReplacesPartialTextAndJoinsSegmentsByIndex() {
        var accumulator = TencentHyASRTranscriptAccumulator()

        XCTAssertEqual(accumulator.accept(index: 0, text: "明早", sliceType: 1), "明早")
        XCTAssertEqual(accumulator.accept(index: 0, text: "明早九点半", sliceType: 1), "明早九点半")
        XCTAssertEqual(accumulator.accept(index: 0, text: "明早9点半。", sliceType: 2), "明早9点半。")

        XCTAssertEqual(accumulator.accept(index: 1, text: "我在楼下等你", sliceType: 1), "明早9点半。我在楼下等你")
        XCTAssertEqual(accumulator.accept(index: 1, text: "别迟到。", sliceType: 2), "明早9点半。别迟到。")
        XCTAssertEqual(accumulator.text, "明早9点半。别迟到。")
    }

    func testAccumulatorIgnoresEmptyStartSlice() {
        var accumulator = TencentHyASRTranscriptAccumulator()
        XCTAssertEqual(accumulator.accept(index: 0, text: "", sliceType: 0), "")
        XCTAssertEqual(accumulator.accept(index: 0, text: "你好", sliceType: 2), "你好")
    }

    // MARK: 错误文案

    func testPermissionAndBillingErrorsPointToTheFix() {
        XCTAssertTrue(TencentHyASRError.handshakeMessage(code: 4002, message: "x")
            .contains("QcloudASRFullAccess"))
        XCTAssertTrue(TencentHyASRError.handshakeMessage(code: 4004, message: "x")
            .contains("后付费"))
    }

    // MARK: 权限要求

    func testHyBackendOnlyNeedsMicrophoneNotSpeechRecognitionPermission() {
        let key = VoiceRecognitionSettings.backendKey
        let old = UserDefaults.standard.object(forKey: key)
        defer {
            if let old { UserDefaults.standard.set(old, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }

        UserDefaults.standard.set(VoiceRecognitionBackend.tencentHyASR.rawValue, forKey: key)
        XCTAssertFalse(VoiceInputService.requiresSpeechPermission)
        XCTAssertTrue(VoiceInputService.permissionGranted(microphone: true, speech: false))
        XCTAssertFalse(VoiceInputService.permissionGranted(microphone: false, speech: true))

        UserDefaults.standard.set(VoiceRecognitionBackend.builtinHyASR.rawValue, forKey: key)
        XCTAssertFalse(VoiceInputService.requiresSpeechPermission)
        XCTAssertTrue(VoiceInputService.permissionGranted(microphone: true, speech: false))

        UserDefaults.standard.set(VoiceRecognitionBackend.system.rawValue, forKey: key)
        XCTAssertTrue(VoiceInputService.requiresSpeechPermission)
        XCTAssertFalse(VoiceInputService.permissionGranted(microphone: true, speech: false))
    }

    func testNewInstallsDefaultToBuiltinHyASR() {
        let key = VoiceRecognitionSettings.backendKey
        let old = UserDefaults.standard.object(forKey: key)
        defer {
            if let old { UserDefaults.standard.set(old, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertEqual(VoiceRecognitionSettings.backend, .builtinHyASR)
        XCTAssertTrue(VoiceRecognitionBackend.builtinHyASR.sendsAudioToCloud)
        XCTAssertFalse(VoiceRecognitionBackend.system.sendsAudioToCloud)
    }

    func testBuiltinSignEndpointFollowsChatEndpoint() {
        XCTAssertTrue(KOKBuiltinService.asrSignEndpoint.hasSuffix("/v1/asr/hy/sign"))
        XCTAssertTrue(KOKBuiltinService.usageEndpoint.hasSuffix("/v1/usage"))
    }

    // MARK: - 音频帧与收尾（离线）

    func testFinishingBeforeSenderRunsPreservesFirstFramePacketOrderAndTail() async {
        let audio = TencentHyASRAudioQueue()
        let source = Data((0..<13_002).map { UInt8(truncatingIfNeeded: $0) })
        audio.append { source.prefix(2) }
        audio.append { source[2..<12_800] }
        audio.append { source.suffix(202) }
        audio.finish()
        audio.finish()
        audio.append { XCTFail("收尾后不应再读音频"); return nil }

        var packets: [TencentHyASRAudioQueue.Packet] = []
        await audio.drain { packets.append($0) }
        XCTAssertEqual(packets, [
            .audio(source.prefix(6400)), .audio(source[6400..<12_800]),
            .audio(source.suffix(202)), .end
        ])
    }

    func testShortUtteranceKeepsBothConvertedBuffersInOnePacket() async throws {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false
        ))
        let audio = TencentHyASRAudioQueue()
        let converter = TencentHyASRPCM16Converter()
        for value: Float in [0.25, -0.25] {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2400))
            buffer.frameLength = 2400
            let samples = try XCTUnwrap(buffer.floatChannelData?[0])
            for index in 0..<2400 { samples[index] = value }
            audio.append { converter.convert(buffer) }
        }
        audio.finish()
        var packets: [TencentHyASRAudioQueue.Packet] = []
        await audio.drain { packets.append($0) }
        XCTAssertEqual(packets.count, 2)
        XCTAssertEqual(packets.last, .end)
        guard case .audio(let data) = packets.first else { return XCTFail("缺少音频") }
        XCTAssertEqual(Double(data.count), 3200, accuracy: 64)
        guard data.count >= 2402 else { return }
        data.withUnsafeBytes { bytes in
            XCTAssertGreaterThan(bytes.loadUnaligned(fromByteOffset: 800, as: Int16.self), 0)
            XCTAssertLessThan(bytes.loadUnaligned(fromByteOffset: 2400, as: Int16.self), 0)
        }
    }

    func testFinishingWhileLastBufferIsConvertingIncludesItBeforeEnd() async {
        let audio = TencentHyASRAudioQueue()
        let entered = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let tail = Data([0x11, 0x22])
        DispatchQueue.global().async {
            audio.append {
                entered.continuation.finish()
                _ = resume.wait(timeout: .now() + 2)
                return tail
            }
        }
        var iterator = entered.stream.makeAsyncIterator()
        _ = await iterator.next()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { resume.signal() }
        audio.finish()
        var packets: [TencentHyASRAudioQueue.Packet] = []
        await audio.drain { packets.append($0) }
        XCTAssertEqual(packets, [.audio(tail), .end])
    }

    func testCancellingDiscardsBacklogAndDoesNotSendEnd() async {
        let audio = TencentHyASRAudioQueue()
        audio.append { Data(repeating: 5, count: 12_804) }
        audio.finish()
        var sent: [TencentHyASRAudioQueue.Packet] = []
        await audio.drain { packet in
            sent.append(packet)
            audio.cancel()
        }
        XCTAssertEqual(sent, [.audio(Data(repeating: 5, count: 6400))])
    }

    func testCancellingSenderDuringLastPartialPacketSkipsEnd() async {
        let audio = TencentHyASRAudioQueue()
        audio.append { Data([1, 2]) }
        audio.finish()
        let sender = Task {
            var sent: [TencentHyASRAudioQueue.Packet] = []
            await audio.drain { packet in
                sent.append(packet)
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return sent
        }
        let sent = await sender.value
        XCTAssertEqual(sent, [.audio(Data([1, 2]))])
    }

    func testFinalSignalBeforeAndDuringWaitAndAfterTimeout() async {
        let early = TencentHyASRCompletion()
        early.complete()
        await early.wait(seconds: 1)
        XCTAssertTrue(early.isDone)

        let normal = TencentHyASRCompletion()
        let waiting = Task { await normal.wait(seconds: 1) }
        await Task.yield()
        normal.complete()
        await waiting.value
        XCTAssertTrue(normal.isDone)

        let timeout = TencentHyASRCompletion()
        await timeout.wait(seconds: 0.005)
        XCTAssertFalse(timeout.isDone)
        timeout.complete()
        XCTAssertTrue(timeout.isDone)
    }

    func testConverterTurns48kFloatStereoInto16kMonoInt16() async throws {
        let inputFormat = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: false
        ))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 4800))
        buffer.frameLength = 4800
        for channel in 0..<2 {
            let samples = try XCTUnwrap(buffer.floatChannelData?[channel])
            for index in 0..<4800 {
                samples[index] = Float(sin(Double(index) * 0.02)) * 0.2
            }
        }

        let converter = TencentHyASRPCM16Converter()
        let data = try XCTUnwrap(converter.convert(buffer))
        // 100ms @ 16kHz / 16bit mono = 3200 bytes（重采样器两侧可能各少/多几帧）。
        XCTAssertGreaterThan(data.count, 3000)
        XCTAssertLessThan(data.count, 3400)
        XCTAssertEqual(data.count % 2, 0)
    }
}
