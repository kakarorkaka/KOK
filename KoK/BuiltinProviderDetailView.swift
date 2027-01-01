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
    private enum TestState: Equatable {
        case idle
        case running
        case ok(String)
        case failed(String)
    }

    private var model: ProviderModel? {
        provider.models.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            UsageSummaryCard()
            SettingsSectionHeader("连接")
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsRow("每次测试消耗 1 次额度") {
                        Button("测试连接") { runTest() }
                            .buttonStyle(KOKSubtleButtonStyle())
                            .disabled(testState == .running || model == nil)
                    }

                    if testState != .idle {
                        SettingsRowDivider()
                        SettingsRawRow {
                            testStatusView
                        }
                    }
                }
            }

            SettingsNote("请求经 api.openvoice.top 转发至 DeepSeek。内置服务不保存请求正文。")

            SettingsSectionHeader("模型")
            SettingsCard {
                VStack(spacing: 0) {
                    if let model {
                        modelRow(model)
                    } else {
                        SettingsRawRow {
                            Text("暂无模型")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkMuted)
                        }
                    }
                }
            }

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

    private func runTest() {
        guard let model else { return }
        testState = .running
        Task {
            let outcome = await EngineTester.test(
                modelID: model.id,
                name: provider.name,
                type: provider.type,
                apiURL: provider.apiURL,
                apiKey: provider.apiKey,
                modelName: model.modelName,
                modelDisplayName: model.name
            )
            testState = outcome.succeeded ? .ok(outcome.message) : .failed(outcome.message)
            await UsageSummaryModel.shared.reload()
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
                "翻译",
                active: manager.isTranslationDefault(model.id),
                help: "设为默认翻译模型"
            ) {
                manager.selectEngine(id: model.id)
            }
            chip(
                "提问",
                active: manager.isChatDefault(model.id),
                help: "设为默认提问模型"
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
                .frame(width: 34, height: 20)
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
