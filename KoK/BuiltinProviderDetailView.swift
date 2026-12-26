//
//  BuiltinProviderDetailView.swift
//  KoK
//
//  引擎设置里的「KoK 内置」详情：只看得到状态、额度和模型，
//  API Key / 地址 / 删除入口都由服务端和内置模型固定住。
//

import AppKit
import SwiftUI

struct BuiltinProviderDetailView: View {
    let provider: Provider
    @ObservedObject var manager = EngineManager.shared

    @State private var testState: TestState = .idle
    @State private var usageState: UsageState = .loading

    private enum TestState: Equatable {
        case idle
        case running
        case ok(String)
        case failed(String)
    }

    private enum UsageState: Equatable {
        case loading
        case loaded(BuiltinServiceUsage)
        case failed
    }

    private var model: ProviderModel? {
        provider.models.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("内置服务", hint: "免配置")
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsRawRow {
                        HStack(alignment: .top, spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(KOKAccent.base.opacity(0.12))
                                    .frame(width: 36, height: 36)
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(KOKAccent.strong)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("打开即用")
                                    .font(KOKType.control)
                                    .foregroundStyle(KOKColor.ink)
                                Text("无需填写 API Key，请求经 api.openvoice.top 转发到 DeepSeek。")
                                    .font(KOKType.caption)
                                    .foregroundStyle(KOKColor.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            Spacer(minLength: 0)
                        }
                    }

                    SettingsRowDivider()

                    SettingsRow("今日额度") {
                        usageView
                    }

                    SettingsRowDivider()

                    SettingsRow("测试连接") {
                        Button {
                            runTest()
                        } label: {
                            Label("测试", systemImage: "bolt")
                        }
                        .buttonStyle(KOKSubtleButtonStyle())
                        .disabled(testState == .running || model == nil)
                        .help("发一条测试请求，会占用一次今日额度")
                    }

                    if testState != .idle {
                        SettingsRowDivider()
                        SettingsRawRow {
                            testStatusView
                        }
                    }
                }
            }

            SettingsSectionHeader("模型")
            SettingsCard {
                VStack(spacing: 0) {
                    if let model {
                        modelRow(model)
                    } else {
                        SettingsRawRow {
                            Text("还没有模型")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkMuted)
                        }
                    }
                }
            }

            SettingsNote("内置服务不保存请求正文。额度用完后，可在左侧添加自己的服务商继续使用；也可以随时切换回自己的引擎。")
        }
        .onAppear { refreshUsage() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshUsage()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refreshUsage()
        }
    }

    // MARK: - 额度和测试状态

    @ViewBuilder
    private var usageView: some View {
        switch usageState {
        case .loading:
            HStack(spacing: 6) {
                ProgressView()
                    .scaleEffect(0.5)
                Text("读取中…")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
            }
        case .loaded(let usage):
            quotaText(usage.install)
                .help("每日按北京时间重置；额度由服务端管理")
        case .failed:
            Text("额度由服务端管理")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.inkMuted)
        }
    }

    @ViewBuilder
    private func quotaText(_ amount: BuiltinServiceUsage.Amount) -> some View {
        if amount.limit <= 0 {
            Text("不限")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.inkSecondary)
        } else if let remaining = amount.remaining {
            Text("剩余 \(remaining) / \(amount.limit) 次")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(remaining == 0 ? KOKColor.danger : KOKColor.ink)
        } else {
            Text("已用 \(amount.used) 次")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(KOKColor.inkSecondary)
        }
    }

    @ViewBuilder
    private var testStatusView: some View {
        switch testState {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: 6) {
                ProgressView()
                    .scaleEffect(0.5)
                Text("正在测试…")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
            }
        case .ok(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.success)
                .lineLimit(3)
        case .failed(let message):
            Label(message, systemImage: "xmark.circle.fill")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.danger)
                .lineLimit(4)
        }
    }

    private func refreshUsage() {
        Task {
            do {
                let usage = try await BuiltinServiceClient.fetchUsage()
                usageState = .loaded(usage)
            } catch {
                usageState = .failed
            }
        }
    }

    private func runTest() {
        guard let model else { return }
        testState = .running
        Task {
            let outcome = await EngineTester.test(
                name: provider.name,
                type: provider.type,
                apiURL: provider.apiURL,
                apiKey: provider.apiKey,
                modelName: model.modelName,
                modelDisplayName: model.name
            )
            testState = outcome.succeeded ? .ok(outcome.message) : .failed(outcome.message)
            refreshUsage()
        }
    }

    // MARK: - 模型行

    private func modelRow(_ model: ProviderModel) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name)
                    .font(KOKType.control)
                    .foregroundStyle(KOKColor.ink)
                Text(model.modelName)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(KOKColor.inkSecondary)
            }

            Spacer(minLength: 8)

            chip(
                "译",
                active: manager.isTranslationDefault(model.id),
                help: "设为翻译默认"
            ) {
                manager.selectEngine(id: model.id)
            }
            chip(
                "聊",
                active: manager.isChatDefault(model.id),
                help: "设为对话默认"
            ) {
                manager.selectChatEngine(id: model.id)
            }
        }
        .padding(.horizontal, KOKSettings.rowPaddingH)
        .padding(.vertical, KOKSettings.rowPaddingV)
    }

    private func chip(
        _ title: String,
        active: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 22, height: 20)
                .background(active ? KOKAccent.base : KOKColor.surfaceSubtle)
                .foregroundStyle(active ? KOKAccent.onAccent : KOKColor.inkSecondary)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(active ? Color.clear : KOKColor.hairline, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .help(help)
        // 选中态只靠底色表达，读屏听不出哪个是当前默认：补上 isSelected 和「当前」。
        .accessibilityLabel(active ? "\(help)，当前" : help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
