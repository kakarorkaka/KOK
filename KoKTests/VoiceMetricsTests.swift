//
//  VoiceMetricsTests.swift
//  KoKTests
//
//  语音性能账本的聚合逻辑：token、成功率、P50/P95。
//

import XCTest

@MainActor
final class VoiceMetricsTests: XCTestCase {
    func testSummaryAggregatesTokensOutcomesAndPercentiles() {
        let now = Date()
        let events = [
            makeEvent(
                createdAt: now,
                outcome: .inserted,
                usedAI: true,
                aiApplied: true,
                inputTokens: 100,
                outputTokens: 20,
                cachedInputTokens: 10,
                reasoningTokens: 5,
                sttLatency: 0.5,
                llmLatency: 1.0,
                insertLatency: 0.1,
                totalLatency: 2.0
            ),
            makeEvent(
                createdAt: now,
                outcome: .fallbackNoTarget,
                usedAI: true,
                aiApplied: false,
                inputTokens: 80,
                outputTokens: 15,
                cachedInputTokens: nil,
                reasoningTokens: nil,
                sttLatency: 0.4,
                llmLatency: 0.8,
                insertLatency: 0.05,
                totalLatency: 1.5
            ),
            makeEvent(
                createdAt: now,
                outcome: .emptyTranscript,
                usedAI: false,
                aiApplied: false,
                inputTokens: nil,
                outputTokens: nil,
                cachedInputTokens: nil,
                reasoningTokens: nil,
                sttLatency: 0.3,
                llmLatency: nil,
                insertLatency: nil,
                totalLatency: 0.5
            ),
        ]

        let summary = VoiceMetricsStore.summarize(events)

        XCTAssertEqual(summary.count, 3)
        XCTAssertEqual(summary.insertedCount, 1)
        XCTAssertEqual(summary.fallbackCount, 2)
        XCTAssertEqual(summary.usedAICount, 2)
        XCTAssertEqual(summary.aiAppliedCount, 1)
        XCTAssertEqual(summary.inputTokens, 180)
        XCTAssertEqual(summary.outputTokens, 35)
        XCTAssertEqual(summary.cachedInputTokens, 10)
        XCTAssertEqual(summary.reasoningTokens, 5)

        XCTAssertEqual(summary.sttLatencyP50 ?? 0, 0.4, accuracy: 0.0001)
        XCTAssertEqual(summary.llmLatencyP50 ?? 0, 0.9, accuracy: 0.0001)
        XCTAssertEqual(summary.totalLatencyP50 ?? 0, 1.5, accuracy: 0.0001)
        XCTAssertEqual(summary.totalLatencyP95 ?? 0, 1.95, accuracy: 0.0001)
    }

    private func makeEvent(
        createdAt: Date,
        outcome: VoiceDictationOutcome,
        usedAI: Bool,
        aiApplied: Bool,
        inputTokens: Int?,
        outputTokens: Int?,
        cachedInputTokens: Int?,
        reasoningTokens: Int?,
        sttLatency: TimeInterval?,
        llmLatency: TimeInterval?,
        insertLatency: TimeInterval?,
        totalLatency: TimeInterval?
    ) -> VoiceDictationMetric {
        VoiceDictationMetric(
            id: UUID(),
            createdAt: createdAt,
            targetApp: "测试 App",
            modelName: usedAI ? "deepseek-flash" : nil,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cachedInputTokens: cachedInputTokens,
            reasoningTokens: reasoningTokens,
            rawChars: 40,
            finalChars: 36,
            speechDuration: 12,
            sttLatency: sttLatency,
            llmLatency: llmLatency,
            insertLatency: insertLatency,
            totalLatency: totalLatency,
            outcome: outcome,
            usedAI: usedAI,
            aiApplied: aiApplied,
            disabledThinking: usedAI ? true : nil
        )
    }
}
