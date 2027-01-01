//
//  VoiceMetricsStore.swift
//  KoK
//
//  语音输入的性能与用量账本。
//
//  只记时间、token、目标 App、模型和结果，不记转写文字、不记录音。
//  每一条是一个 JSONL 行，方便直接用文本工具或脚本聚合。
//

import Foundation

enum VoiceDictationOutcome: String, Codable {
    case inserted
    case fallbackNoTarget
    case fallbackAccessibility
    case fallbackSecureInput
    case emptyTranscript
    case failed
}

/// 实时听写和文件评测共用同一口径。只保留固定标签，不把失败详情或转写传给账本。
struct VoicePolishMetrics {
    let route: String
    let status: String
    let repairAttempted: Bool?
    let latency: TimeInterval
    let usedAI: Bool
    let aiApplied: Bool
    var llmLatency: TimeInterval? { usedAI ? latency : nil }

    init(
        outcome: VoicePolishOutcome?,
        resolution: VoiceRecoveryPolicy.Resolution,
        direct: Bool,
        latency: TimeInterval
    ) {
        usedAI = outcome?.localOnly != true
        aiApplied = usedAI && resolution.aiApplied
        route = usedAI ? (direct ? "direct" : "model") : "local"
        status = resolution.fallback.map { VoiceRecoveryPolicy.fallbackLabel($0) } ?? "success"
        repairAttempted = outcome?.repairAttempted
        self.latency = latency
    }
}

struct VoiceDictationMetric: Codable, Identifiable {
    let id: UUID
    let createdAt: Date
    let targetApp: String
    let modelName: String?

    let inputTokens: Int?
    let outputTokens: Int?
    let cachedInputTokens: Int?
    let reasoningTokens: Int?

    let rawChars: Int?
    let finalChars: Int?

    /// 从录音器就绪到松开/再次按 Fn（不等于真实说话时长）。
    let speechDuration: TimeInterval?
    /// 松开到系统语音识别结束。
    let sttLatency: TimeInterval?
    /// 该次 AI 整理请求的墙钟耗时（包括超时）。
    let llmLatency: TimeInterval?
    let insertLatency: TimeInterval?
    /// 松开到最终插入/回退完成。
    let totalLatency: TimeInterval?

    let outcome: VoiceDictationOutcome
    let usedAI: Bool
    let aiApplied: Bool
    let disabledThinking: Bool?

    // 单调时钟、单位秒。HUD 指标仅表示请求显示或状态更新，不等于屏幕首帧。
    var hudRequestLatency: TimeInterval?
    var recorderReadyLatency: TimeInterval?
    var finishFeedbackLatency: TimeInterval?
    /// 本地整理也计时，但不计入 llmLatency。旧版本日志及未触发整理的记录没有这些字段。
    var polishLatency: TimeInterval?
    var polishRoute: String?
    var polishStatus: String?
    var polishRepairAttempted: Bool?
}

struct VoiceMetricsSummary {
    let count: Int
    let insertedCount: Int
    let fallbackCount: Int
    let usedAICount: Int
    let aiAppliedCount: Int

    let inputTokens: Int
    let outputTokens: Int
    let cachedInputTokens: Int
    let reasoningTokens: Int

    let sttLatencyP50: TimeInterval?
    let llmLatencyP50: TimeInterval?
    let totalLatencyP50: TimeInterval?
    let totalLatencyP95: TimeInterval?
    let lastPolish: VoiceDictationMetric?
}

@MainActor
final class VoiceMetricsStore {
    static let shared = VoiceMetricsStore()

    private let fileURL: URL

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
    }

    private static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return KoKStorage.directory(in: base)
            .appendingPathComponent("voice-metrics.jsonl")
    }

    func record(_ metric: VoiceDictationMetric) {
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var data = try? encoder.encode(metric) else { return }
        data.append(0x0A)

        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    func loadEvents() -> [VoiceDictationMetric] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var events: [VoiceDictationMetric] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard let data = String(line).data(using: .utf8),
                  let event = try? decoder.decode(VoiceDictationMetric.self, from: data) else {
                continue
            }
            events.append(event)
        }
        return events
    }

    func summary(days: Int = 30, now: Date = Date()) -> VoiceMetricsSummary {
        let cutoff = now.addingTimeInterval(-Double(max(0, days)) * 24 * 60 * 60)
        let events = loadEvents().filter { $0.createdAt >= cutoff }
        return Self.summarize(events)
    }

    static func summarize(_ events: [VoiceDictationMetric]) -> VoiceMetricsSummary {
        let inserted = events.filter { $0.outcome == .inserted }.count
        let usedAI = events.filter(\.usedAI).count
        let appliedAI = events.filter(\.aiApplied).count

        let stt = events.compactMap(\.sttLatency)
        let llm = events.compactMap(\.llmLatency)
        let total = events.compactMap(\.totalLatency)

        return VoiceMetricsSummary(
            count: events.count,
            insertedCount: inserted,
            fallbackCount: events.count - inserted,
            usedAICount: usedAI,
            aiAppliedCount: appliedAI,
            inputTokens: events.compactMap(\.inputTokens).reduce(0, +),
            outputTokens: events.compactMap(\.outputTokens).reduce(0, +),
            cachedInputTokens: events.compactMap(\.cachedInputTokens).reduce(0, +),
            reasoningTokens: events.compactMap(\.reasoningTokens).reduce(0, +),
            sttLatencyP50: percentile(stt, 50),
            llmLatencyP50: percentile(llm, 50),
            totalLatencyP50: percentile(total, 50),
            totalLatencyP95: percentile(total, 95),
            lastPolish: events.last { $0.polishRoute != nil && $0.polishLatency != nil }
        )
    }

    private static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rank = min(1, max(0, p / 100)) * Double(sorted.count - 1)
        let lower = Int(rank.rounded(.down))
        let upper = Int(rank.rounded(.up))
        guard lower != upper else { return sorted[lower] }
        let fraction = rank - Double(lower)
        return sorted[lower] * (1 - fraction) + sorted[upper] * fraction
    }
}
