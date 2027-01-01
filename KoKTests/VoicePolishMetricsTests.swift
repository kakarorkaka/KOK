import XCTest

@MainActor
final class VoicePolishMetricsTests: XCTestCase {
    func testLocalEditHasPolishLatencyButNoModelCall() {
        let result = VoicePolishOutcome(
            text: "收到。", usage: nil, initialViolations: [], finalViolations: [],
            repairAttempted: false, failure: nil, localOnly: true
        )
        let metrics = makeMetrics(result, direct: true)
        XCTAssertEqual(metrics.route, "local")
        XCTAssertEqual(metrics.status, "success")
        XCTAssertEqual(metrics.repairAttempted, false)
        XCTAssertEqual(metrics.latency, 0.125)
        XCTAssertNil(metrics.llmLatency)
        XCTAssertFalse(metrics.usedAI)
        XCTAssertFalse(metrics.aiApplied)
    }

    func testModelAttemptCountsEvenIfUnchangedOrRejected() {
        let unchanged = VoicePolishOutcome(
            text: "收到", usage: nil, initialViolations: [], finalViolations: [],
            repairAttempted: true, failure: nil
        )
        let direct = makeMetrics(unchanged, direct: true)
        XCTAssertTrue(direct.usedAI)
        XCTAssertFalse(direct.aiApplied)
        XCTAssertEqual(direct.route, "direct")
        XCTAssertEqual(direct.repairAttempted, true)
        XCTAssertEqual(direct.llmLatency, direct.latency)

        let failed = VoicePolishOutcome(
            text: nil, usage: nil, initialViolations: [], finalViolations: [],
            repairAttempted: false, failure: .error("不应出现在指标中的详情")
        )
        let model = makeMetrics(failed, direct: false)
        XCTAssertTrue(model.usedAI)
        XCTAssertFalse(model.aiApplied)
        XCTAssertEqual(model.route, "model")
        XCTAssertEqual(model.status, "error")

        let expired = makeMetrics(nil, direct: false)
        XCTAssertEqual(expired.status, "deadline")
        XCTAssertNil(expired.repairAttempted)
        XCTAssertEqual(expired.llmLatency, expired.latency)
    }

    func testOldMetricsRemainDecodableAndMissingLabelsAreOmitted() throws {
        let legacy = Data("""
        {"id":"11111111-1111-1111-1111-111111111111","createdAt":0,"targetApp":"Test",
         "outcome":"inserted","usedAI":false,"aiApplied":false,"totalLatency":0.25}
        """.utf8)
        var metric = try JSONDecoder().decode(VoiceDictationMetric.self, from: legacy)
        XCTAssertNil(VoiceMetricsStore.summarize([metric]).lastPolish)
        XCTAssertNil(metric.polishRoute)
        XCTAssertNil(metric.polishStatus)
        XCTAssertNil(metric.polishRepairAttempted)
        XCTAssertNil(metric.polishLatency)
        let encoded = try JSONEncoder().encode(metric)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("polish"))

        metric.polishRoute = "local"
        metric.polishStatus = "success"
        metric.polishRepairAttempted = false
        metric.polishLatency = 0.005
        let roundTrip = try JSONDecoder().decode(VoiceDictationMetric.self, from: JSONEncoder().encode(metric))
        XCTAssertEqual(roundTrip.polishLatency, 0.005)
        XCTAssertNil(roundTrip.llmLatency)
        XCTAssertEqual(VoiceMetricsStore.summarize([roundTrip]).usedAICount, 0)
        XCTAssertEqual(VoiceMetricsStore.summarize([roundTrip]).lastPolish?.polishRoute, "local")
    }

    private func makeMetrics(_ outcome: VoicePolishOutcome?, direct: Bool) -> VoicePolishMetrics {
        VoicePolishMetrics(
            outcome: outcome,
            resolution: VoiceRecoveryPolicy.resolve(raw: "收到", outcome: outcome),
            direct: direct, latency: 0.125
        )
    }
}
