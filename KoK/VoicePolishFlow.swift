//
//  VoicePolishFlow.swift
//  KoK
//
//  实时听写和离线评测共用的整理流程：
//  生成一版整理稿 → 本地保真校验 → 失败时带反馈重写一次 → 仍失败就放弃。
//
//  超时预算从第一版请求开始计算，重写不会突破总预算；因此重写只在
//  第一版已经较快返回且校验失败时发生，不会把感受上的延迟明显拉长。
//

import Foundation

struct VoicePolishContext {
    let level: VoicePolishLevel
    let appName: String?
    let bundleIdentifier: String?
    let terms: [String]
    let appToneEnabled: Bool
}

enum VoicePolishFailure: Equatable {
    case timeout
    case error(String)
    case empty
    case guardRejected([VoicePolishViolation])
}

struct VoicePolishOutcome {
    /// nil 表示没有可用的整理结果，调用方应退回原始转写。
    let text: String?
    let usage: LLMUsage?
    let initialViolations: [VoicePolishViolation]
    let finalViolations: [VoicePolishViolation]
    let repairAttempted: Bool
    let failure: VoicePolishFailure?
    var localOnly = false
}

@MainActor
protocol VoicePolishCompleting {
    func complete(
        messages: [ChatMessage],
        using config: EngineConfig,
        disableThinking: Bool
    ) async throws -> LLMCompletion
}

/// 实时路径使用的实现；测试可以注入脚本化的客户端来覆盖重写/回退分支。
@MainActor
struct LiveVoicePolishClient: VoicePolishCompleting {
    func complete(
        messages: [ChatMessage],
        using config: EngineConfig,
        disableThinking: Bool
    ) async throws -> LLMCompletion {
        try await LLMClient().completeWithUsage(
            messages: messages,
            using: config,
            disableThinking: disableThinking,
            temperature: VoicePolishFlow.temperature,
            topP: VoicePolishFlow.topP,
            forVoicePolish: true
        )
    }
}

@MainActor
enum VoicePolishFlow {
    /// 语音整理偏「忠实的编辑」，温度不宜高；具体值用离线评测确认。
    static let temperature: Double = 0.2
    static let topP: Double = 0.9

    /// 预留至少一次首稿的耗时给重写，剩余时间不足就保留原文。
    private static let minimumRepairBudget: TimeInterval = 1.0

    static func run(
        raw: String,
        context: VoicePolishContext,
        config: EngineConfig,
        disableThinking: Bool,
        timeout: TimeInterval,
        client: VoicePolishCompleting? = nil
    ) async -> VoicePolishOutcome {
        guard !Task.isCancelled else {
            return VoicePolishOutcome(text: nil, usage: nil, initialViolations: [], finalViolations: [],
                                      repairAttempted: false, failure: .error("cancelled"))
        }
        if let reply = VoicePolishSource.localReply(raw, context: context) {
            return VoicePolishOutcome(text: reply, usage: nil, initialViolations: [], finalViolations: [],
                                      repairAttempted: false, failure: nil, localOnly: true)
        }
        let started = ProcessInfo.processInfo.systemUptime
        let resolvedClient = client ?? LiveVoicePolishClient()

        let primaryMessages = VoicePolishPrompt.messages(
            text: raw,
            level: context.level,
            appName: context.appName,
            bundleIdentifier: context.bundleIdentifier,
            terms: context.terms,
            appToneEnabled: context.appToneEnabled
        )
        let primary = await completeWithTimeout(
            messages: primaryMessages,
            using: config,
            disableThinking: disableThinking,
            seconds: timeout,
            client: resolvedClient
        )

        switch primary {
        case .timeout:
            return VoicePolishOutcome(
                text: nil,
                usage: nil,
                initialViolations: [],
                finalViolations: [],
                repairAttempted: false,
                failure: .timeout
            )
        case .failure(let message):
            return VoicePolishOutcome(
                text: nil,
                usage: nil,
                initialViolations: [],
                finalViolations: [],
                repairAttempted: false,
                failure: .error(message)
            )
        case .success(let completion):
            let draft = VoicePolishSource.draft(completion.text, raw: raw)
            guard !draft.isEmpty else {
                return VoicePolishOutcome(
                    text: nil,
                    usage: completion.usage,
                    initialViolations: [.empty],
                    finalViolations: [.empty],
                    repairAttempted: false,
                    failure: .empty
                )
            }

            let initialCheck = VoicePolishGuard.inspect(
                raw: raw,
                polished: draft,
                level: context.level,
                terms: context.terms
            )
            if initialCheck.passed {
                return VoicePolishOutcome(
                    text: draft,
                    usage: completion.usage,
                    initialViolations: [],
                    finalViolations: [],
                    repairAttempted: false,
                    failure: nil
                )
            }

            let elapsed = ProcessInfo.processInfo.systemUptime - started
            let remaining = timeout - elapsed
            guard !Task.isCancelled, remaining >= max(minimumRepairBudget, elapsed) else {
                return VoicePolishOutcome(
                    text: nil,
                    usage: completion.usage,
                    initialViolations: initialCheck.violations,
                    finalViolations: initialCheck.violations,
                    repairAttempted: false,
                    failure: .guardRejected(initialCheck.violations)
                )
            }

            let repairMessages = VoicePolishPrompt.repairMessages(
                raw: raw,
                previousDraft: draft,
                violations: initialCheck.violations,
                level: context.level,
                appName: context.appName,
                bundleIdentifier: context.bundleIdentifier,
                terms: context.terms,
                appToneEnabled: context.appToneEnabled
            )
            let repair = await completeWithTimeout(
                messages: repairMessages,
                using: config,
                disableThinking: disableThinking,
                seconds: remaining,
                client: resolvedClient
            )

            switch repair {
            case .success(let repairedCompletion):
                let repairedText = VoicePolishSource.draft(repairedCompletion.text, raw: raw)
                let usage = addUsage(completion.usage, repairedCompletion.usage)
                guard !repairedText.isEmpty else {
                    return VoicePolishOutcome(
                        text: nil,
                        usage: usage,
                        initialViolations: initialCheck.violations,
                        finalViolations: [.empty],
                        repairAttempted: true,
                        failure: .guardRejected([.empty])
                    )
                }

                let recheck = VoicePolishGuard.inspect(
                    raw: raw,
                    polished: repairedText,
                    level: context.level,
                    terms: context.terms
                )
                if recheck.passed {
                    return VoicePolishOutcome(
                        text: repairedText,
                        usage: usage,
                        initialViolations: initialCheck.violations,
                        finalViolations: [],
                        repairAttempted: true,
                        failure: nil
                    )
                }
                return VoicePolishOutcome(
                    text: nil,
                    usage: usage,
                    initialViolations: initialCheck.violations,
                    finalViolations: recheck.violations,
                    repairAttempted: true,
                    failure: .guardRejected(recheck.violations)
                )
            case .timeout, .failure:
                return VoicePolishOutcome(
                    text: nil,
                    usage: completion.usage,
                    initialViolations: initialCheck.violations,
                    finalViolations: initialCheck.violations,
                    repairAttempted: true,
                    failure: .guardRejected(initialCheck.violations)
                )
            }
        }
    }

    // MARK: - 请求

    private enum Attempt {
        case success(LLMCompletion)
        case failure(String)
        case timeout
    }

    private static func completeWithTimeout(
        messages: [ChatMessage],
        using config: EngineConfig,
        disableThinking: Bool,
        seconds: TimeInterval,
        client: VoicePolishCompleting
    ) async -> Attempt {
        guard seconds > 0 else { return .timeout }

        return await withTaskGroup(of: Attempt.self) { group in
            group.addTask { @MainActor in
                do {
                    try Task.checkCancellation()
                    let completion = try await client.complete(
                        messages: messages,
                        using: config,
                        disableThinking: disableThinking
                    )
                    return .success(completion)
                } catch {
                    return .failure(error.localizedDescription)
                }
            }
            group.addTask {
                let nanoseconds = UInt64(max(0.05, seconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                return .timeout
            }

            let first = await group.next() ?? .timeout
            group.cancelAll()
            return first
        }
    }

    private static func addUsage(_ lhs: LLMUsage?, _ rhs: LLMUsage?) -> LLMUsage? {
        switch (lhs, rhs) {
        case (nil, nil):
            return nil
        case (let value?, nil):
            return value
        case (nil, let value?):
            return value
        case (let left?, let right?):
            return LLMUsage(
                inputTokens: left.inputTokens + right.inputTokens,
                outputTokens: left.outputTokens + right.outputTokens,
                cachedInputTokens: sumOptional(left.cachedInputTokens, right.cachedInputTokens),
                reasoningTokens: sumOptional(left.reasoningTokens, right.reasoningTokens)
            )
        }
    }

    private static func sumOptional(_ lhs: Int?, _ rhs: Int?) -> Int? {
        switch (lhs, rhs) {
        case (nil, nil):
            return nil
        case (let value?, nil):
            return value
        case (nil, let value?):
            return value
        case (let left?, let right?):
            return left + right
        }
    }
}
