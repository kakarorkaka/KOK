//
//  UsageMetricsSection.swift
//  KoK
//
//  「使用数据」设置：把记了什么、不记什么、只写本机这三条讲清楚，
//  并且给用户一键关闭、清空、导出的能力。
//
//  这不是可有可无的开关：没有这三个数（激活、首次成功、留存），
//  团队只能凭感觉决定下一步；而「闭环」成立与否只能靠数据判断。
//  但它必须建立在「用户随时能看见、能关掉」的基础上。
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
            SettingsSectionHeader("使用数据", hint: enabled ? "只写本机，不上传" : "已关闭")

            SettingsCard {
                VStack(spacing: 0) {
                    SettingsToggleRow(
                        "记录使用数据",
                        subtitle: "只记动作类型、成败、耗时与 App 类别",
                        isOn: $enabled
                    )

                    SettingsRowDivider()

                    if let summary, enabled {
                        metricRow("首次成功用时", firstSuccessText(summary))
                        SettingsRowDivider()
                        metricRow("近 \(summary.windowDays) 天活跃", "\(summary.activeDays) 天")
                        SettingsRowDivider()
                        metricRow("成功的写回 / 插入", "\(summary.appliedResults) 次")
                        SettingsRowDivider()
                        metricRow("用过几种输入方式", "\(summary.inputModes.count) 种")
                        SettingsRowDivider()
                        metricRow("翻译 / 提问成功率", rateText(summary))
                        SettingsRowDivider()
                    } else {
                        SettingsRawRow {
                            Text(enabled ? "还没有数据，用几次之后回来查看" : "已关闭：一条都不记录")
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
                                Label("导出…", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(KOKLinkButtonStyle())
                            .disabled(isExporting || !enabled)

                            Button {
                                UsageMetricsStore.shared.clear()
                                refresh()
                            } label: {
                                Label("清除", systemImage: "trash")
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

            SettingsNote("""
            不记录任何文字、图片、音频、文件名或 App 名字；事件里只有动作类型、耗时与 App 类别。
            数据只写在本机，保留 \(UsageMetricsStore.retentionDays) 天，不上传。
            """)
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
        guard let interval = summary.timeToFirstSuccess else { return "还没有成功过" }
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
            exportMessage = "还没有可导出的数据"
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
