//
//  VoiceTranscriptAccumulatorTests.swift
//  KoKTests
//
//  SFSpeechRecognizer 的本地识别在停顿后会只返回新一段的 bestTranscription。
//  这里用真实测到的结果序列验证：旧段落要保留，累积式结果不能重复拼接。
//

import XCTest

@MainActor
final class VoiceTranscriptAccumulatorTests: XCTestCase {
    func testPauseSegmentResetKeepsEarlierSpeech() {
        var accumulator = VoiceTranscriptAccumulator()

        XCTAssertEqual(accumulator.accept("我想问一下这个功能", isFinalSegment: false), "我想问一下这个功能")
        XCTAssertEqual(accumulator.accept("我想问一下这个功能", isFinalSegment: true), "我想问一下这个功能")

        // 本机 macOS 15.7 的 SFSpeechRecognizer 在长停顿后从「为」重新开始。
        XCTAssertEqual(accumulator.accept("为", isFinalSegment: false), "我想问一下这个功能为")
        XCTAssertEqual(accumulator.accept("为什么中间停顿", isFinalSegment: false), "我想问一下这个功能为什么中间停顿")
        XCTAssertEqual(accumulator.accept("为什么中间停顿就会丢掉前面的？", isFinalSegment: true),
                       "我想问一下这个功能为什么中间停顿就会丢掉前面的？")
    }

    func testCumulativeRecognizerResultsDoNotDuplicateEarlierText() {
        var accumulator = VoiceTranscriptAccumulator()

        XCTAssertEqual(accumulator.accept("Hello", isFinalSegment: false), "Hello")
        XCTAssertEqual(accumulator.accept("Hello world", isFinalSegment: false), "Hello world")
        XCTAssertEqual(accumulator.accept("Hello world.", isFinalSegment: true), "Hello world.")
        XCTAssertEqual(accumulator.accept("Hello world. How", isFinalSegment: false), "Hello world. How")
        XCTAssertEqual(accumulator.accept("Hello world. How are you?", isFinalSegment: true),
                       "Hello world. How are you?")
    }

    func testCompletedSegmentContainingOnlyNewSpeechIsAppended() {
        var accumulator = VoiceTranscriptAccumulator()
        accumulator.accept("第一段。", isFinalSegment: true)

        XCTAssertEqual(accumulator.accept("第二段。", isFinalSegment: true), "第一段。第二段。")

        accumulator.reset()
        accumulator.accept("Hello.", isFinalSegment: true)
        XCTAssertEqual(accumulator.accept("World.", isFinalSegment: true), "Hello. World.")
    }

    func testEmptyPartialDoesNotEraseAccumulatedText() {
        var accumulator = VoiceTranscriptAccumulator()
        accumulator.accept("你好", isFinalSegment: false)

        XCTAssertEqual(accumulator.accept("   ", isFinalSegment: false), "你好")
        XCTAssertEqual(accumulator.accept("", isFinalSegment: true), "你好")
    }
}
