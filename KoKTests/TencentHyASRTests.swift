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
