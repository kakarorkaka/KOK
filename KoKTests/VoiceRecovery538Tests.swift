//
//  VoiceRecovery538Tests.swift
//  KoKTests
//
//  538-V 听写收尾恢复策略的回归用例：
//  - 整理失败 / 超时 / 校验拒绝时必须保留原文，且不把被拒绝的整理稿交出去；
//  - 整理流程不按时返回时，硬截止到点必须立即交还控制权，不再等它的结果；
//  - 取消这轮听写时立即结束等待。
//

import XCTest

@MainActor
final class VoiceRecovery538Tests: XCTestCase {

    private let raw = "呃，那个，明天下午三点开会，记得带电脑。"

    // MARK: - 成功路径

    func testValidatedPolishReplacesRaw() {
        let polished = "明天下午三点开会，记得带电脑。"
        let resolution = VoiceRecoveryPolicy.resolve(raw: raw, outcome: outcome(text: polished))

        XCTAssertEqual(resolution.text, polished)
        XCTAssertTrue(resolution.usedPolishedText)
        XCTAssertTrue(resolution.aiApplied)
        XCTAssertNil(resolution.fallback)
        XCTAssertNil(VoiceRecoveryPolicy.fallbackNotice(resolution.fallback))
    }

    func testValidatedPolishIdenticalToRawDoesNotClaimAIApplied() {
        let resolution = VoiceRecoveryPolicy.resolve(raw: raw, outcome: outcome(text: raw))

        XCTAssertEqual(resolution.text, raw)
        XCTAssertTrue(resolution.usedPolishedText)
        XCTAssertFalse(resolution.aiApplied)
        XCTAssertNil(resolution.fallback)
    }

    // MARK: - 整理失败：原文必须可用

    func testPolishTimeoutKeepsRaw() {
        let resolution = VoiceRecoveryPolicy.resolve(raw: raw, outcome: outcome(text: nil, failure: .timeout))

        XCTAssertEqual(resolution.text, raw)
        XCTAssertFalse(resolution.usedPolishedText)
        XCTAssertFalse(resolution.aiApplied)
        XCTAssertEqual(resolution.fallback, .flowFailed(.timeout))
        let notice = VoiceRecoveryPolicy.fallbackNotice(resolution.fallback)
        XCTAssertEqual(notice, "整理超时，已插入原始转写，请核对")
        XCTAssertEqual(VoiceRecoveryPolicy.fallbackLabel(resolution.fallback), "timeout")
    }

    func testPolishErrorKeepsRaw() {
        let resolution = VoiceRecoveryPolicy.resolve(
            raw: raw,
            outcome: outcome(text: nil, failure: .error("服务暂时不可用"))
        )

        XCTAssertEqual(resolution.text, raw)
        XCTAssertFalse(resolution.usedPolishedText)
        XCTAssertFalse(resolution.aiApplied)
        XCTAssertEqual(resolution.fallback, .flowFailed(.error("服务暂时不可用")))
        XCTAssertEqual(
            VoiceRecoveryPolicy.fallbackNotice(resolution.fallback),
            "整理失败，已插入原始转写，请核对"
        )
        XCTAssertEqual(VoiceRecoveryPolicy.fallbackLabel(resolution.fallback), "error")
    }

    func testPolishEmptyKeepsRaw() {
        let resolution = VoiceRecoveryPolicy.resolve(raw: raw, outcome: outcome(text: nil, failure: .empty))

        XCTAssertEqual(resolution.text, raw)
        XCTAssertFalse(resolution.usedPolishedText)
        XCTAssertEqual(resolution.fallback, .flowFailed(.empty))
        XCTAssertEqual(
            VoiceRecoveryPolicy.fallbackNotice(resolution.fallback),
            "整理没有返回内容，已插入原始转写，请核对"
        )
        XCTAssertEqual(VoiceRecoveryPolicy.fallbackLabel(resolution.fallback), "empty")
    }

    func testGuardRejectedDraftNeverReplacesRaw() {
        let raw = "把 401 改成错误提示，别改数字。"
        let violations: [VoicePolishViolation] = [.missingProtectedToken("401"), .changedNegation]
        let rejected = outcome(
            text: "把错误码改成错误提示。",
            failure: .guardRejected(violations),
            repairAttempted: true
        )
        let resolution = VoiceRecoveryPolicy.resolve(raw: raw, outcome: rejected)

        XCTAssertEqual(resolution.text, raw)
        XCTAssertFalse(resolution.usedPolishedText)
        XCTAssertFalse(resolution.aiApplied)
        XCTAssertEqual(resolution.fallback, .flowFailed(.guardRejected(violations)))
        XCTAssertEqual(
            VoiceRecoveryPolicy.fallbackNotice(resolution.fallback),
            "整理未通过校验，已插入原始转写，请核对"
        )
        XCTAssertEqual(VoiceRecoveryPolicy.fallbackLabel(resolution.fallback), "guardRejected")
    }

    /// 防御性约束：即使流程意外带回了文本，只要报告了失败就绝不采用那段文本。
    func testFailedOutcomeWithTextStillKeepsRaw() {
        let resolution = VoiceRecoveryPolicy.resolve(
            raw: "把 401 改成错误提示。",
            outcome: outcome(
                text: "把错误码改成错误提示。",
                failure: .guardRejected([.missingProtectedToken("401")])
            )
        )

        XCTAssertEqual(resolution.text, "把 401 改成错误提示。")
        XCTAssertFalse(resolution.usedPolishedText)
        XCTAssertFalse(resolution.aiApplied)
        XCTAssertNotNil(resolution.fallback)
    }

    func testMissingOrBlankDraftWithoutFailureKeepsRaw() {
        for draft in [nil, "", "   \n"] as [String?] {
            let resolution = VoiceRecoveryPolicy.resolve(raw: raw, outcome: outcome(text: draft))
            XCTAssertEqual(resolution.text, raw, "draft=\(String(describing: draft))")
            XCTAssertFalse(resolution.usedPolishedText)
            XCTAssertFalse(resolution.aiApplied)
            XCTAssertEqual(resolution.fallback, .flowFailed(.empty))
        }
    }

    // MARK: - 硬截止 / 取消

    func testHardDeadlineKeepsRawAndIsReported() {
        // outcome == nil 表示整理没有在硬截止内返回（或被打断）。
        let resolution = VoiceRecoveryPolicy.resolve(raw: raw, outcome: nil)

        XCTAssertEqual(resolution.text, raw)
        XCTAssertFalse(resolution.usedPolishedText)
        XCTAssertFalse(resolution.aiApplied)
        XCTAssertEqual(resolution.fallback, .timedOut)
        XCTAssertEqual(
            VoiceRecoveryPolicy.fallbackNotice(resolution.fallback),
            "整理超时，已插入原始转写，请核对"
        )
        XCTAssertEqual(VoiceRecoveryPolicy.fallbackLabel(resolution.fallback), "deadline")
    }

    func testFallbackNoticeIsNilWithoutFallback() {
        XCTAssertNil(VoiceRecoveryPolicy.fallbackNotice(nil))
        XCTAssertEqual(VoiceRecoveryPolicy.fallbackLabel(nil), "none")
    }

    func testDeadlineReturnsValueWhenOperationFinishesInTime() async {
        let result = await VoiceRecoveryPolicy.runWithDeadline(seconds: 1) { () -> String in
            await Task.yield()
            return "done"
        }

        guard case .value(let value) = result else {
            return XCTFail("在预算内完成的整理应返回其结果")
        }
        XCTAssertEqual(value, "done")
    }

    /// 模拟挂住、对取消无响应的整理请求：到硬截止必须立即返回，而不是等请求自己结束。
    func testDeadlineExpiresWhenOperationDoesNotCooperate() async {
        var resumeLate: (() -> Void)?
        let started = Date()
        let result = await VoiceRecoveryPolicy.runWithDeadline(seconds: 0.2) { () -> VoicePolishOutcome? in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                resumeLate = { continuation.resume() }
            }
            return self.outcome(text: "迟到的整理稿")
        }
        let elapsed = Date().timeIntervalSince(started)

        guard case .expired = result else {
            return XCTFail("整理不返回时，硬截止应返回 expired")
        }
        XCTAssertLessThan(elapsed, 1.0, "硬截止必须不等整理任务结束就交还控制权")

        // 承诺过的迟到结果在截止之后才回来：它不能再影响已经做出的恢复决定。
        resumeLate?()
        await Task.yield()
        let resolution = VoiceRecoveryPolicy.resolve(raw: raw, outcome: nil)
        XCTAssertEqual(resolution.text, raw)
        XCTAssertEqual(resolution.fallback, .timedOut)
    }

    /// 用户收回这轮听写（取消）时，不应继续等到整理预算耗尽。
    func testCancellationEndsWaitImmediately() async {
        var release: CheckedContinuation<Void, Never>?
        let task = Task { @MainActor in
            await VoiceRecoveryPolicy.runWithDeadline(seconds: 5) { () -> String in
                await withCheckedContinuation { release = $0 }
                return "unreachable"
            }
        }
        try? await Task.sleep(nanoseconds: 80_000_000)

        let started = Date()
        task.cancel()
        let result = await task.value
        release?.resume()
        let elapsed = Date().timeIntervalSince(started)

        guard case .cancelled = result else {
            return XCTFail("取消应立即结束等待，而不是等到截止时间")
        }
        XCTAssertLessThan(elapsed, 1.0)
    }

    /// 控制器在硬截止触发后走的分支：用原文继续、并给出「整理超时」提示。
    func testExpiredDeadlineComposesToRawRecovery() async {
        let result = await VoiceRecoveryPolicy.runWithDeadline(seconds: 0.05) { () -> VoicePolishOutcome? in
            try? await Task.sleep(for: .seconds(2))
            return nil
        }
        let outcome: VoicePolishOutcome?
        switch result {
        case .value(let value):
            outcome = value
        case .expired, .cancelled:
            outcome = nil
        }

        let resolution = VoiceRecoveryPolicy.resolve(raw: raw, outcome: outcome)
        XCTAssertEqual(resolution.text, raw)
        XCTAssertFalse(resolution.usedPolishedText)
        XCTAssertEqual(resolution.fallback, .timedOut)
        XCTAssertNotNil(VoiceRecoveryPolicy.fallbackNotice(resolution.fallback))
    }

    // MARK: - Helpers

    private func outcome(
        text: String?,
        failure: VoicePolishFailure? = nil,
        repairAttempted: Bool = false
    ) -> VoicePolishOutcome {
        VoicePolishOutcome(
            text: text,
            usage: nil,
            initialViolations: [],
            finalViolations: [],
            repairAttempted: repairAttempted,
            failure: failure
        )
    }
}
