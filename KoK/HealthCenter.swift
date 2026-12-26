//
//  HealthCenter.swift
//  KoK
//
//  权限与健康中心 + 本地诊断导出。
//
//  回答两个问题：「现在有什么不工作？」和「出问题时怎么把事实带走？」
//  导出的报告只包含状态、计数和版本，**不包含任何 API Key、转写文字、对话内容或词条**。
//  报告只写到用户自己选的位置，不上传。
//

import SwiftUI
import AppKit
import AVFoundation
import Speech
import UniformTypeIdentifiers

// MARK: - 诊断报告

/// 脱敏诊断报告。刻意用纯数据 + 纯函数组装，方便单测验证「不会带出敏感内容」。
struct DiagnosticsReport: Equatable {
    struct Line: Equatable {
        let title: String
        let value: String
    }

    var sections: [Line] = []

    mutating func add(_ title: String, _ value: String) {
        sections.append(Line(title: title, value: value))
    }

    func render() -> String {
        let stamp = Date().formatted(date: .numeric, time: .standard)
        var out = "# KoK 诊断报告\n生成时间：\(stamp)\n\n"
        for line in sections {
            out += "- \(line.title)：\(line.value)\n"
        }
        out += "\n本报告不含 API Key、转写文字、对话内容与词条。\n"
        return out
    }
}

enum DiagnosticsCollector {
    /// 采集当前状态。`secureStoreAvailable` 由调用方注入，便于测试。
    @MainActor
    static func collect(secureStoreAvailable: Bool? = nil) -> DiagnosticsReport {
        var report = DiagnosticsReport()

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"
        report.add("版本", "\(version) (\(build))")
        report.add("系统", ProcessInfo.processInfo.operatingSystemVersionString)
        report.add("架构", arch)

        // 权限
        report.add("辅助功能", Permissions.accessibilityTrusted ? "已授权" : "未授权")
        report.add("麦克风", describe(Permissions.microphoneStatus))
        report.add("语音识别", describe(Permissions.speechStatus))
        report.add("屏幕录制", Permissions.screenRecordingGranted ? "已授权" : "未授权")

        // 服务：只报数量和协议类型，不报名称、地址和 Key。
        let manager = EngineManager.shared
        let enabled = manager.providers.filter(\.isEnabled)
        report.add("启用服务商", "\(enabled.count) 个")
        report.add("可用模型", "\(manager.engines.count) 个")
        report.add("对话模型", "\(manager.chatEngines.count) 个")
        report.add("凭据安全存储", (secureStoreAvailable ?? SecureCredentials.shared.isSecureStoreAvailable) ? "钥匙串" : "退回明文（钥匙串不可写）")

        // 语音
        report.add("识别引擎", VoiceRecognitionSettings.backend.rawValue)
        report.add("腾讯云凭据", VoiceRecognitionSettings.tencentConfiguration == nil ? "未配置" : "已配置")

        // 本机数据：只报条数，不报内容。
        report.add("语音历史", "\(VoiceHistoryStore.shared.entries.count) 条")
        report.add("个人词典", "\(VoiceDictionaryStore.shared.terms.count) 个词")
        report.add("结果历史", "\(ResultStore.shared.records.count) 条")
        let archiveExists = FileManager.default.fileExists(atPath: ConversationStore.shared.storedURL.path)
        report.add("对话存档", archiveExists ? "有" : "无")
        report.add("诊断日志", Diagnostics.isEnabled ? "已开启" : "关闭（默认）")

        return report
    }

    private static var arch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    private static func describe(_ status: AVAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "已授权"
        case .denied: return "已拒绝"
        case .restricted: return "受限"
        case .notDetermined: return "未询问"
        @unknown default: return "未知"
        }
    }

    private static func describe(_ status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "已授权"
        case .denied: return "已拒绝"
        case .restricted: return "受限"
        case .notDetermined: return "未询问"
        @unknown default: return "未知"
        }
    }
}

// MARK: - 健康中心（设置 ▸ 通用）

/// 「健康」分组：把最容易卡住用户的四件事摆在一起，每一行都带下一步。
struct HealthCenterSection: View {
    @ObservedObject private var engineManager = EngineManager.shared
    @State private var secureStoreAvailable = SecureCredentials.shared.isSecureStoreAvailable
    @State private var exporting = false
    @State private var exportMessage: String?

    private var hasEngine: Bool { !engineManager.engines.isEmpty }
    private var hasChatEngine: Bool { !engineManager.chatEngines.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("健康", hint: allHealthy ? "一切正常" : "有 \(issueCount) 项需要处理")
            SettingsCard {
                VStack(spacing: 0) {
                    healthRow(
                        title: "翻译服务",
                        healthy: hasEngine,
                        detail: hasEngine ? "已就绪" : "还没有可用模型",
                        actionTitle: hasEngine ? nil : "去添加"
                    ) {
                        SettingsRouter.shared.scrollTarget = SettingsAnchor.llm.rawValue
                    }

                    SettingsRowDivider()
                    healthRow(
                        title: "对话服务",
                        healthy: hasChatEngine,
                        detail: hasChatEngine ? "已就绪" : "需要一个支持对话的模型",
                        actionTitle: hasChatEngine ? nil : "去添加"
                    ) {
                        SettingsRouter.shared.scrollTarget = SettingsAnchor.llm.rawValue
                    }

                    SettingsRowDivider()
                    healthRow(
                        title: "凭据安全存储",
                        healthy: secureStoreAvailable,
                        detail: secureStoreAvailable ? "API Key 保存在钥匙串" : "钥匙串不可写，Key 暂存在本机明文",
                        actionTitle: nil,
                        action: {}
                    )

                    SettingsRowDivider()
                    SettingsRawRow(verticalPadding: 8) {
                        HStack(spacing: 10) {
                            Button {
                                exportReport()
                            } label: {
                                Label("导出诊断信息…", systemImage: "doc.text.magnifyingglass")
                            }
                            .buttonStyle(KOKLinkButtonStyle())
                            .disabled(exporting)

                            if let exportMessage {
                                Text(exportMessage)
                                    .font(KOKType.caption)
                                    .foregroundStyle(KOKColor.inkSecondary)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
            SettingsNote("诊断信息只包含版本、权限状态和条数，不含 API Key、转写文字、对话内容与词条；只写到你选的位置，不上传。")
        }
        .onAppear { secureStoreAvailable = SecureCredentials.shared.isSecureStoreAvailable }
    }

    private var issueCount: Int {
        var count = 0
        if !hasEngine { count += 1 }
        if !hasChatEngine { count += 1 }
        if !secureStoreAvailable { count += 1 }
        return count
    }

    private var allHealthy: Bool { issueCount == 0 }

    private func healthRow(
        title: String,
        healthy: Bool,
        detail: String,
        actionTitle: String?,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: healthy ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(healthy ? KOKColor.success : KOKColor.warning)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(KOKType.control)
                    .foregroundStyle(KOKColor.ink)
                Text(detail)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if let actionTitle {
                Button(actionTitle) { action() }
                    .buttonStyle(KOKSubtleButtonStyle())
                    .fixedSize()
            }
        }
        .padding(.horizontal, KOKSettings.rowPaddingH)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)，\(detail)")
    }

    private func exportReport() {
        exporting = true
        let report = DiagnosticsCollector.collect(secureStoreAvailable: secureStoreAvailable).render()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "KoK-诊断报告.txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.begin { response in
            exporting = false
            guard response == .OK, let url = panel.url else { return }
            do {
                try report.write(to: url, atomically: true, encoding: .utf8)
                exportMessage = "已导出"
                KOKAccessibility.announce("诊断信息已导出")
            } catch {
                exportMessage = "导出失败"
                Diagnostics.log("health: 导出诊断失败 \(error.localizedDescription)")
            }
        }
    }
}
