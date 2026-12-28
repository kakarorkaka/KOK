//
//  UsageMetricsSection.swift
//  KoK
//
//  设置 ▸ 高级 ▸ 使用数据
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct UsageMetricsSection: View {
    @State private var enabled = UsageMetricsStore.shared.isEnabled
    @State private var summary: UsageSummary?
    @State private var exportMessage: String?
    @State private var isExporting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("使用数据")

            SettingsCard {
                VStack(spacing: 0) {
                    SettingsToggleRow(
                        "记录使用数据",
                        subtitle: "仅记录操作类型、成败、耗时和 App 类别。",
                        isOn: $enabled
                    )

                    SettingsRowDivider()

                    if let summary, enabled {
                        metricRow("首次成功用时", firstSuccessText(summary))
                        SettingsRowDivider()
                        metricRow("近 \(summary.windowDays) 天活跃", "\(summary.activeDays) 天")
                        SettingsRowDivider()
                        metricRow("写回或插入成功", "\(summary.appliedResults) 次")
                        SettingsRowDivider()
                        metricRow("已用输入方式", "\(summary.inputModes.count) 种")
                        SettingsRowDivider()
                        metricRow("翻译 / 提问成功率", rateText(summary))
                        SettingsRowDivider()
                    } else if enabled {
                        SettingsRawRow {
                            Text("暂无使用数据")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkMuted)
                        }
                        SettingsRowDivider()
                    }

                    SettingsRawRow(verticalPadding: 8) {
                        HStack(spacing: 10) {
                            Button {
                                exportEvents()
                            } label: {
                                Label("导出…", systemImage: "square.and.arrow.down")
                                    .fontWeight(.regular)
                            }
                            .buttonStyle(KOKLinkButtonStyle())
                            .disabled(isExporting || !enabled)

                            Button {
                                UsageMetricsStore.shared.clear()
                                refresh()
                            } label: {
                                Label("清空使用数据", systemImage: "trash")
                                    .fontWeight(.regular)
                            }
                            .buttonStyle(KOKLinkButtonStyle(color: KOKColor.danger))
                            .disabled(!enabled)

                            if let exportMessage {
                                Text(exportMessage)
                                    .font(KOKType.caption)
                                    .foregroundStyle(KOKColor.inkSecondary)
                            }
                        }
                    }
                }
            }

            SettingsNote("本机保留 \(UsageMetricsStore.retentionDays) 天，不上传。不记录文字、图片、音频、文件名或 App 名称。")
        }
        .onAppear { refresh() }
        .onChange(of: enabled) { _, newValue in
            UsageMetricsStore.shared.setEnabled(newValue)
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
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

    private func refresh() {
        summary = UsageMetricsStore.shared.summary(days: 30)
    }

    private func firstSuccessText(_ summary: UsageSummary) -> String {
        guard let interval = summary.timeToFirstSuccess else { return "—" }
        if interval < 60 { return String(format: "%.0f 秒", interval) }
        if interval < 3600 { return String(format: "%.0f 分钟", interval / 60) }
        return String(format: "%.1f 小时", interval / 3600)
    }

    private func rateText(_ summary: UsageSummary) -> String {
        let translate = summary.successRate(success: .translateCompleted, failure: .translateFailed)
        let ask = summary.successRate(success: .askCompleted, failure: .askFailed)
        return "\(percent(translate)) / \(percent(ask))"
    }

    private func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.0f%%", value * 100)
    }

    private func exportEvents() {
        let text = UsageMetricsStore.shared.exportJSONL()
        guard !text.isEmpty else {
            exportMessage = "暂无可导出的数据"
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "KoK-使用数据.jsonl"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        isExporting = true
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            exportMessage = "已导出到 \(url.lastPathComponent)"
        } catch {
            exportMessage = "导出失败：\(error.localizedDescription)"
        }
        isExporting = false
    }
}
