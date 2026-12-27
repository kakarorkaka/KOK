//
//  ServiceHealth.swift
//  KoK
//
//  服务健康：内置服务的今日额度状态，以及「换用自己的服务」的下一步。
//
//  只有三件事：把额度分成够用 / 紧张 / 用完三档、给出一句能看懂的话、
//  以及在用完时把用户带到能解决问题的地方（添加自己的服务商）。
//

import SwiftUI

/// 内置服务今日额度的档位。
enum BuiltinQuotaLevel: Equatable {
    case healthy
    case low
    case exhausted

    static func classify(_ amount: BuiltinServiceUsage.Amount) -> BuiltinQuotaLevel {
        let remaining = amount.remaining ?? max(0, amount.limit - amount.used)
        return classify(remaining: remaining, limit: amount.limit)
    }

    /// Pro 的「本月额度」也走这套分档
    static func classify(remaining: Int, limit: Int) -> BuiltinQuotaLevel {
        if remaining <= 0 { return .exhausted }
        // 剩余不足两成算紧张：提前提醒，别等到用完才发现。
        if limit > 0, Double(remaining) / Double(limit) < 0.2 { return .low }
        return .healthy
    }
}

/// 「服务」页顶部的额度提示条。够用时不显示，不占主路径。
struct BuiltinQuotaBanner: View {
    let onManageProviders: () -> Void

    @State private var level: BuiltinQuotaLevel?
    @State private var remaining: Int?
    @State private var isPro = false

    var body: some View {
        Group {
            if let level, level != .healthy {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: level == .exhausted ? "exclamationmark.triangle.fill" : "info.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(level == .exhausted ? KOKColor.warning : KOKColor.inkSecondary)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(level == .exhausted
                             ? (isPro ? "内置服务本月额度已用完" : "内置服务今日额度已用完")
                             : (isPro ? "内置服务本月额度快用完了" : "内置服务今日额度快用完了"))
                            .font(KOKType.control)
                            .foregroundStyle(KOKColor.ink)
                        Text(level == .exhausted
                             ? (isPro ? "下个月 1 日会自动恢复；现在可以添加自己的服务继续用。"
                                      : "明天会自动恢复；现在可以添加自己的服务继续用。")
                             : "剩余 \(remaining ?? 0) 次；额度用完后需要等\(isPro ? "下个月" : "明天")，或换用自己的服务。")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    Button("添加自己的服务") { onManageProviders() }
                        .buttonStyle(KOKSubtleButtonStyle())
                        .fixedSize()
                }
                .padding(.horizontal, KOKSettings.rowPaddingH)
                .padding(.vertical, 10)
                .background(
                    (level == .exhausted ? KOKColor.warning : KOKColor.inkSecondary).opacity(0.08),
                    in: RoundedRectangle(cornerRadius: KOKRadius.control, style: .continuous)
                )
                .padding(.bottom, 10)
                .accessibilityElement(children: .combine)
            }
        }
        .task { await refresh() }
    }

    private func refresh() async {
        guard let usage = try? await BuiltinServiceClient.fetchUsage() else {
            // 查不到额度就不打扰用户：额度只是提示，不是主路径。
            level = nil
            return
        }
        isPro = usage.isPro
        if usage.isPro, let credits = usage.credits {
            level = BuiltinQuotaLevel.classify(remaining: credits.chat.remaining, limit: credits.chat.limit)
            remaining = credits.chat.remaining
        } else {
            let amount = usage.install
            level = BuiltinQuotaLevel.classify(amount)
            remaining = amount.remaining ?? max(0, amount.limit - amount.used)
        }
    }
}
