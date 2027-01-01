import SwiftUI
import Combine

/// Never project a daily allowance into a monthly plan, or treat a missing meter as zero.
enum QuotaReading: Equatable {
    case unavailable, unlimited, count(remaining: Int, limit: Int)

    init(daily: BuiltinServiceUsage.Amount?) {
        guard let daily else { self = .unavailable; return }
        guard daily.limit > 0 else { self = .unlimited; return }
        self = .count(remaining: max(0, daily.remaining ?? daily.limit - daily.used), limit: daily.limit)
    }

    init(credit: BuiltinServiceUsage.CreditAmount?) {
        guard let credit else { self = .unavailable; return }
        self = .count(remaining: max(0, credit.remaining), limit: max(0, credit.limit))
    }

    var label: String {
        switch self {
        case .unavailable: return "暂未提供"
        case .unlimited: return "不限次"
        case .count(let left, let limit): return "剩余 \(left) / \(limit) 次"
        }
    }

    var isEmpty: Bool {
        if case .count(0, _) = self { return true }
        return false
    }
}

extension BuiltinServiceUsage {
    var textQuota: QuotaReading { isPro ? .init(credit: credits?.chat) : .init(daily: install) }
    var voiceQuota: QuotaReading { isPro ? .init(credit: credits?.asr) : .init(daily: asrInstall) }
}

@MainActor
final class UsageSummaryModel: ObservableObject {
    static let shared = UsageSummaryModel()
    @Published private(set) var usage: BuiltinServiceUsage?
    @Published private(set) var loading = false
    @Published private(set) var failed = false
    private var generation = 0

    func reload(force: Bool = false) async {
        guard !KoKStorage.isTesting, !loading || force else { return }
        generation += 1
        let request = generation
        loading = true
        defer { if generation == request { loading = false } }
        do {
            let next = try await BuiltinServiceClient.fetchUsage()
            guard generation == request else { return }
            usage = next
            failed = false
        } catch {
            if generation == request && !Task.isCancelled { failed = true }
        }
    }
}

struct UsageSummaryCard: View {
    @ObservedObject private var model = UsageSummaryModel.shared
    @AppStorage(VoiceRecognitionSettings.backendKey) private var backend = VoiceRecognitionBackend.builtinHyASR.rawValue
    @State private var expanding = false
    @State private var code = ""
    @State private var redeeming = false
    @State private var outcome: String?
    @State private var success = false
    var preview: BuiltinServiceUsage? = nil

    var body: some View {
        let usage = preview ?? model.usage
        SettingsCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 9) {
                    Text(usage?.isPro == true ? "KoK Pro" : "KoK 内置")
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(KOKColor.ink)
                    if let usage {
                        Text(period(usage)).font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
                    }
                    Spacer(minLength: 4)
                    if model.loading { ProgressView().controlSize(.small) }
                    Button { Task { await model.reload() } } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).disabled(model.loading || redeeming)
                        .accessibilityLabel("刷新额度").help("刷新额度")
                    Button(expanding ? "收起" : "兑换 Pro") {
                        expanding.toggle()
                        if !expanding { code = ""; outcome = nil }
                    }.buttonStyle(KOKSubtleButtonStyle()).disabled(redeeming)
                }
                if let usage {
                    HStack(spacing: 26) {
                        meter("文字", icon: "text.alignleft", reading: usage.textQuota)
                        meter("语音识别", icon: "waveform", reading: usage.voiceQuota)
                    }
                    if usage.voiceQuota.isEmpty && backend == VoiceRecognitionBackend.builtinHyASR.rawValue {
                        HStack {
                            Text("内置语音已用完，切换后可继续听写。")
                            Spacer()
                            Button("使用系统识别") { VoiceQuotaRecovery.useSystem() }.buttonStyle(KOKLinkButtonStyle())
                        }.font(KOKType.control)
                    }
                    if usage.textQuota.isEmpty {
                        Text("内置文字额度已用完，可在下方添加服务商并切换默认服务。")
                            .font(KOKType.caption).foregroundStyle(KOKColor.warning)
                    }
                }
                if model.failed {
                    Text(usage == nil ? "未能读取额度，请检查网络并刷新。" : "刷新失败，显示上次查询结果。")
                        .font(KOKType.caption).foregroundStyle(KOKColor.warning)
                }
                if expanding {
                    HStack {
                        SecureField("输入 Pro 兑换码", text: $code).disabled(redeeming)
                            .onChange(of: code) { _, _ in if !success { outcome = nil } }
                            .onSubmit { redeem() }
                        Button(redeeming ? "正在兑换…" : "确认兑换") { redeem() }
                            .buttonStyle(KOKPrimaryButtonStyle(height: 28))
                            .disabled(redeeming || trimmedCode.isEmpty)
                    }
                }
                if let outcome {
                    Text(outcome).font(KOKType.caption).foregroundStyle(success ? KOKColor.success : KOKColor.danger)
                }
            }.padding(16)
        }
        .onAppear { if preview == nil { Task { await model.reload() } } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if preview == nil { Task { await model.reload() } }
        }
    }

    private func period(_ usage: BuiltinServiceUsage) -> String {
        guard usage.isPro else { return "今日额度 · 北京时间零点重置" }
        if let until = usage.proUntil, !until.isEmpty { return "本月额度 · 有效期至 \(until)" }
        return "本月额度"
    }

    private func meter(_ title: String, icon: String, reading: QuotaReading) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: icon).font(KOKType.label)
                Spacer(minLength: 2)
                Text(reading.label).font(KOKType.caption).monospacedDigit()
                    .foregroundStyle(reading.isEmpty ? KOKColor.danger : KOKColor.inkSecondary)
            }
            if case let .count(remaining, limit) = reading {
                let level = BuiltinQuotaLevel.classify(remaining: remaining, limit: limit)
                ProgressView(value: min(1, Double(remaining) / Double(max(1, limit))))
                    .tint(level == .healthy ? KOKAccent.base : KOKColor.warning)
                    .progressViewStyle(.linear).accessibilityHidden(true)
            } else {
                Color.clear.frame(height: 4)
            }
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }

    private var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func redeem() {
        guard !redeeming, !trimmedCode.isEmpty else { return }
        let token = trimmedCode
        redeeming = true
        outcome = nil
        Task {
            defer { redeeming = false }
            do {
                let result = try await BuiltinServiceClient.redeem(code: token)
                success = true
                code = ""
                expanding = false
                outcome = result.proUntil.map { "已兑换 Pro，有效期至 \($0)" } ?? "已兑换 Pro"
                await model.reload(force: true)
            } catch {
                success = false
                outcome = error.localizedDescription
            }
        }
    }
}
