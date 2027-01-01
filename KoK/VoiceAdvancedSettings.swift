//
//  VoiceAdvancedSettings.swift
//  KoK
//
//  语音性能：最近 30 天的耗时与 token 账本。
//  识别引擎、腾讯云凭据和整理细项已经并进「模型」页，这里不再重复。
//

import AppKit
import SwiftUI

struct VoicePerformanceSection: View {
    @State private var metricsSummary: VoiceMetricsSummary?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("语音性能", hint: "最近 30 天")
            SettingsCard {
                VStack(spacing: 0) {
                    if let summary = metricsSummary, summary.count > 0 {
                        if let last = summary.lastPolish {
                            metricRow("上次整理", polishDetail(last))
                            SettingsRowDivider()
                            metricRow("识别收尾 / 整理 / 写回",
                                      [last.sttLatency, last.polishLatency, last.insertLatency].map(formatLatency).joined(separator: " / "))
                            SettingsRowDivider()
                        }
                        metricRow("语音输入", "\(summary.count) 次")
                        SettingsRowDivider()
                        metricRow("插入成功 / 回退", "\(summary.insertedCount) / \(summary.fallbackCount)")
                        SettingsRowDivider()
                        metricRow("输入 / 输出 tokens", "\(summary.inputTokens) / \(summary.outputTokens)")
                        if summary.cachedInputTokens > 0 || summary.reasoningTokens > 0 {
                            SettingsRowDivider()
                            metricRow("缓存输入 / 思考 tokens", "\(summary.cachedInputTokens) / \(summary.reasoningTokens)")
                        }
                        SettingsRowDivider()
                        metricRow("总延迟 P50 / P95", "\(formatLatency(summary.totalLatencyP50)) / \(formatLatency(summary.totalLatencyP95))")
                        SettingsRowDivider()
                        metricRow("转写 / AI 整理 P50", "\(formatLatency(summary.sttLatencyP50)) / \(formatLatency(summary.llmLatencyP50))")
                        SettingsRowDivider()
                        metricRow("AI 整理改动次数 / 总次数", "\(summary.aiAppliedCount) / \(summary.usedAICount)")
                    } else {
                        SettingsRawRow {
                            Text("暂无性能数据")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkMuted)
                        }
                    }
                }
            }
            SettingsNote("本机记录耗时、token 数、目标 App、模型和结果，不含转写文字。")
        }
        .onAppear { refreshMetrics() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshMetrics()
        }
    }

    private func metricRow(_ title: String, _ value: String) -> some View {
        SettingsRow(title) {
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(KOKColor.inkSecondary)
        }
    }

    private func polishDetail(_ last: VoiceDictationMetric) -> String {
        var parts: [String]
        switch last.polishRoute {
        case "local": parts = ["本地短句"]
        case "direct": parts = ["内置直连"]
        default: parts = ["模型整理"]
        }
        if last.polishRepairAttempted == true { parts.append("重试一次") }
        switch last.polishStatus {
        case "timeout", "deadline": parts.append("超时，保留原文")
        case "guardRejected": parts.append("校验未通过，保留原文")
        case "error", "empty": parts.append("未完成，保留原文")
        default: break
        }
        return parts.joined(separator: " · ")
    }

    private func refreshMetrics() {
        metricsSummary = VoiceMetricsStore.shared.summary(days: 30)
    }

    private func formatLatency(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "—" }
        if seconds < 0.001 { return "<1 ms" }
        if seconds < 1 {
            return String(format: "%.0f ms", seconds * 1000)
        }
        return String(format: "%.2f s", seconds)
    }
}
