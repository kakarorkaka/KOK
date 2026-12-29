//
//  VoiceRecoveryPolicy.swift
//  KoK
//
//  说话落字收尾时的恢复策略（纯逻辑：不碰剪贴板、焦点、界面与服务）。
//
//  约束：
//  - 整理稿只有在整理流程成功、且保真校验通过（failure == nil、text 非空）时，
//    才能替换原始转写；
//  - 其它任何情况（超时、报错、空稿、校验拒绝、硬截止）都保留原始转写；
//  - 本策略只决定「用哪段文字」。是否、往哪里写回仍只由 WriteBack 的焦点校验决定，
//    这里不放行任何写回，也不改写隐私/校验规则。
//

import Foundation

/// 一次带硬截止时间的等待的结果。
enum VoiceDeadlineResult<T> {
    /// 被等待的操作在截止时间内返回了。
    case value(T)
    /// 超过了硬截止时间；操作可能仍在后台收尾，但它的结果不会再被采用。
    case expired
    /// 外层任务被取消（用户收回这轮听写）。
    case cancelled
}

enum VoiceRecoveryPolicy {

    /// 整理没有产出可用文本的原因。
    enum PolishFallback: Equatable {
        /// 控制器层硬截止：整理流程没有在预算内返回。
        case timedOut
        /// 整理流程自己报告的失败。
        case flowFailed(VoicePolishFailure)
    }

    /// 一次整理尝试之后实际要使用的文字，以及是否退回了原文。
    struct Resolution: Equatable {
        /// 最终用于写回、兜底与历史的文字；没开整理或整理失败时就是清理过的原文。
        let text: String
        /// 整理稿是否被采用；false 表示使用的是原始转写。
        let usedPolishedText: Bool
        /// 整理稿是否改变了原文（只有 `usedPolishedText` 时才可能为 true）。
        let aiApplied: Bool
        /// 退回了原文的原因；nil 表示没有尝试整理，或整理成功。
        let fallback: PolishFallback?
    }

    /// 整理返回（或硬截止触发）之后，决定用哪段文字。
    ///
    /// - Parameters:
    ///   - raw: 识别服务给出的原始转写。
    ///   - outcome: 整理流程的结果；nil 表示整理没有返回（硬截止或已取消）。
    /// - Note: 即使 `outcome.text` 有内容，只要 `outcome.failure != nil` 也一律退回原文：
    ///   没通过保真校验的稿子不能替换用户说的话。
    static func resolve(raw: String, outcome: VoicePolishOutcome?) -> Resolution {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let outcome else {
            return Resolution(text: cleaned, usedPolishedText: false, aiApplied: false, fallback: .timedOut)
        }
        if let failure = outcome.failure {
            return Resolution(text: cleaned, usedPolishedText: false, aiApplied: false, fallback: .flowFailed(failure))
        }
        guard let polished = outcome.text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !polished.isEmpty else {
            // 没报失败却也没有整理稿：同样只认原文，不把空稿交给写回。
            return Resolution(text: cleaned, usedPolishedText: false, aiApplied: false, fallback: .flowFailed(.empty))
        }
        return Resolution(
            text: polished,
            usedPolishedText: true,
            aiApplied: polished != cleaned,
            fallback: nil
        )
    }

    /// 整理退回原文时给用户的提示；整理成功或没尝试整理时为 nil。
    static func fallbackNotice(_ fallback: PolishFallback?) -> String? {
        guard let fallback else { return nil }
        switch fallback {
        case .timedOut, .flowFailed(.timeout):
            return "整理超时，已插入原始转写，请核对"
        case .flowFailed(.guardRejected):
            return "整理未通过校验，已插入原始转写，请核对"
        case .flowFailed(.empty):
            return "整理没有返回内容，已插入原始转写，请核对"
        case .flowFailed(.error):
            return "整理失败，已插入原始转写，请核对"
        }
    }

    /// 诊断日志用的简短标签（不含任何转写文字）。
    static func fallbackLabel(_ fallback: PolishFallback?) -> String {
        guard let fallback else { return "none" }
        switch fallback {
        case .timedOut: return "deadline"
        case .flowFailed(.timeout): return "timeout"
        case .flowFailed(.error): return "error"
        case .flowFailed(.empty): return "empty"
        case .flowFailed(.guardRejected): return "guardRejected"
        }
    }

    /// 给「可能不响应取消」的整理流程加一层硬截止时间。
    ///
    /// `VoicePolishFlow.run` 的超时是在 Task 组里赛跑：组退出时仍要等所有子任务结束，
    /// 底层请求不理会取消时它不会按时返回（见 VoicePolishFlow.completeWithTimeout）。
    /// 这里在截止时间一到就立即交还控制权，调用方拿原文继续；被放弃的整理任务只会被取消，
    /// 它迟到的结果不会再被读取或用于写回。
    @MainActor
    static func runWithDeadline<T>(
        seconds: TimeInterval,
        operation: @escaping @MainActor () async -> T
    ) async -> VoiceDeadlineResult<T> {
        let runner = VoiceDeadlineRunner<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<VoiceDeadlineResult<T>, Never>) in
                runner.start(seconds: seconds, operation: operation, continuation: continuation)
            }
        } onCancel: {
            Task { @MainActor in runner.cancel() }
        }
    }
}

/// 维护一次硬截止等待的状态：值、到期、取消三者只会有一个生效。
@MainActor
private final class VoiceDeadlineRunner<T> {
    private var continuation: CheckedContinuation<VoiceDeadlineResult<T>, Never>?
    private var operationTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var settled: VoiceDeadlineResult<T>?

    func start(
        seconds: TimeInterval,
        operation: @escaping @MainActor () async -> T,
        continuation: CheckedContinuation<VoiceDeadlineResult<T>, Never>
    ) {
        // 取消可能先于 start 到达（外层任务在注册时已被取消）。
        if let settled {
            continuation.resume(returning: settled)
            return
        }
        self.continuation = continuation
        let nanoseconds = UInt64(max(0, seconds) * 1_000_000_000)
        timerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.settle(.expired)
        }
        operationTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let value = await operation()
            self?.settle(.value(value))
        }
    }

    func cancel() {
        settle(.cancelled)
    }

    private func settle(_ result: VoiceDeadlineResult<T>) {
        guard settled == nil else { return }
        settled = result
        guard let continuation else { return }
        self.continuation = nil
        // 放弃另一个分支：迟到的整理结果只会落到已忽略的 settle 调用上。
        operationTask?.cancel()
        timerTask?.cancel()
        operationTask = nil
        timerTask = nil
        continuation.resume(returning: result)
    }
}
