import SwiftUI

/// 每次只测试明确显示的模型。打开设置不会发送连通性测试请求。
struct ProviderStatusRow: View {
    let provider: Provider
    let engines: [EngineConfig]
    let openDetail: () -> Void

    @ObservedObject private var activity = ServiceActivity.shared
    @State private var choice: UUID?
    @State private var probing = false
    @State private var probeMessage: String?
    @State private var probeRecord: ServiceActivity.Record?
    @State private var probe: Task<Void, Never>?

    private var engine: EngineConfig? {
        if let choice, let selected = engines.first(where: { $0.id == choice }) { return selected }
        return engines.max {
            (activity.records[$0.id]?.latest ?? .distantPast) < (activity.records[$1.id]?.latest ?? .distantPast)
        }
    }

    private var record: ServiceActivity.Record? { engine.flatMap { activity.records[$0.id] } }

    private var keyState: String? {
        guard !provider.isBuiltIn else { return "无需密钥" }
        if provider.hasAPIKey { return "已配置密钥" }
        if let engine, !engine.resolvedAPIKey.isEmpty { return "使用环境变量" }
        return engine == nil || !provider.isEnabled ? "缺少密钥" : nil
    }

    private var missing: String? {
        if !provider.isEnabled { return "已停用" }
        guard let engine else { return "未启用模型" }
        if engine.resolvedAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "缺少密钥" }
        if engine.apiURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "缺少地址" }
        return nil
    }

    private var state: String {
        if let missing { return missing }
        if probing { return "测试中…" }
        guard let record else { return "未验证" }
        return record.needsAttention ? "需要检查" : "上次正常"
    }

    private func timestamp(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(provider.name)
                    .font(KOKType.control)
                    .foregroundStyle(KOKColor.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(state)
                    .font(KOKType.caption)
                    .foregroundStyle(record?.needsAttention == true && missing == nil ? KOKColor.warning : KOKColor.inkSecondary)
                Button("测试连接", action: test)
                    .buttonStyle(KOKSubtleButtonStyle())
                    .accessibilityLabel("测试\(provider.name)连接")
                    .help(missing ?? "发送一条固定测试消息，可能消耗服务额度")
                    .disabled(probing || missing != nil)
                Button("管理…", action: openDetail)
                    .buttonStyle(KOKSubtleButtonStyle())
                    .accessibilityLabel("管理\(provider.name)")
            }
            HStack(spacing: 8) {
                if let engine, !provider.isBuiltIn {
                    if engines.count > 1 {
                        Menu(engine.name) {
                            ForEach(engines) { option in
                                Button(option.name) { choice = option.id }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .frame(maxWidth: 150, alignment: .leading)
                        .accessibilityLabel("查看与测试模型，当前为\(engine.name)")
                    } else { Text(engine.name).lineLimit(1) }
                }
                if let keyState { Text(keyState).fixedSize() }
                if let success = record?.lastSuccess {
                    Text("上次成功：\(timestamp(success))").layoutPriority(1)
                }
            }
            .font(KOKType.caption)
            .foregroundStyle(KOKColor.inkSecondary)

            if let probeMessage, probeRecord == record {
                Text(probeMessage)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
            } else if let failure = record?.lastFailure, let reason = record?.failureSummary {
                Text("上次失败：\(timestamp(failure)) · \(reason)")
                    .font(KOKType.caption)
                    .foregroundStyle(record?.needsAttention == true ? KOKColor.warning : KOKColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, KOKSettings.rowPaddingH)
        .padding(.vertical, KOKSettings.rowPaddingV)
        .onChange(of: engine) { _, _ in invalidateProbe() }
        .onDisappear { invalidateProbe() }
    }

    private func invalidateProbe() {
        probe?.cancel()
        probe = nil
        probing = false
        probeMessage = nil
        probeRecord = nil
    }

    private func test() {
        guard !probing, missing == nil, let engine else { return }
        choice = engine.id
        probing = true
        probeMessage = nil
        probe = Task { @MainActor in
            let result = await EngineTester.test(engine, displayName: provider.isBuiltIn ? provider.name : engine.name)
            guard !Task.isCancelled else { return }
            probing = false
            probeRecord = activity.records[engine.id]
            probeMessage = result.message
            KOKAccessibility.announce(result.message)
        }
    }
}
