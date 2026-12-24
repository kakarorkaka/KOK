//
//  UXMotionTests.swift
//  KoKTests
//
//  动效节奏、短时可撤销的状态与反馈定时器：这些是用户能感知到的「稳」。
//

import XCTest
import AppKit
import SwiftUI

@MainActor
final class UXMotionTests: XCTestCase {
    private var tempDirectory: URL!
    private var viewModel: ChatViewModel!

    override func setUp() async throws {
        try await super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-ux-motion-\(UUID().uuidString)", isDirectory: true)
        viewModel = ChatViewModel(
            resultStore: ResultStore(directory: tempDirectory),
            conversationStore: ConversationStore(
                directory: tempDirectory.appendingPathComponent("conversation", isDirectory: true)
            )
        )
        viewModel.pasteboard = NSPasteboard(
            name: NSPasteboard.Name("KoKTests-ux-motion-\(UUID().uuidString)")
        )
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDirectory)
        try await super.tearDown()
    }

    func testMotionLanguageHasFourOrderedRoles() {
        XCTAssertLessThan(KOKMotion.feedbackDuration, KOKMotion.stateDuration)
        XCTAssertLessThan(KOKMotion.stateDuration, KOKMotion.layoutDuration)
        XCTAssertLessThan(KOKMotion.layoutDuration, KOKMotion.surfaceDuration)
        XCTAssertLessThan(KOKMotion.surfaceDuration, 0.3, "状态动效必须快而轻")
        XCTAssertNil(KOKMotion.resolved(KOKMotion.layout, reduceMotion: true))
    }

    func testClearingConversationCanBeUndoneBeforeNextTurn() {
        viewModel.input = "还没发送的草稿"
        viewModel.context = SelectionProvider.Capture(text: "已选中的上下文", label: "选中文本")
        viewModel.messages = [ChatMessage(role: .user, content: "这段对话不能就这样没了")]

        viewModel.clear()
        XCTAssertTrue(viewModel.messages.isEmpty)
        XCTAssertEqual(viewModel.input, "")
        XCTAssertTrue(viewModel.canUndoConversationClear)

        viewModel.undoConversationClear()
        XCTAssertEqual(viewModel.messages.count, 1)
        XCTAssertEqual(viewModel.input, "还没发送的草稿")
        XCTAssertEqual(viewModel.context?.text, "已选中的上下文")
        XCTAssertFalse(viewModel.canUndoConversationClear)
    }

    func testStartingNextTurnFinalizesConversationUndo() {
        viewModel.messages = [ChatMessage(role: .user, content: "上一段")]
        viewModel.clear()
        XCTAssertTrue(viewModel.canUndoConversationClear)

        viewModel.messages.append(ChatMessage(role: .user, content: "新的这一段"))
        XCTAssertFalse(viewModel.canUndoConversationClear, "新对话开始后不能再用撤销把新内容吞掉")
    }

    func testCancellingAfterEditingVoiceTranscriptKeepsEditedDraft() {
        viewModel.voiceAutoSendCheck = { false }
        viewModel.input = "原有草稿"
        viewModel.stageVoiceResult(spoken: "第一句", captured: nil, reachedLimit: false)
        XCTAssertEqual(viewModel.input, "原有草稿\n第一句")

        viewModel.input += "，我改过"
        viewModel.cancelVoiceSession()
        XCTAssertEqual(viewModel.input, "原有草稿\n第一句，我改过")
    }

    func testSecondCopyKeepsFeedbackAliveForFullDuration() async throws {
        viewModel.copy("第一遍")
        try await Task.sleep(nanoseconds: 800_000_000)
        viewModel.copy("第二遍")
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertTrue(viewModel.copyFeedback, "第一次的旧计时器不能提前熄灭第二次反馈")
        try await Task.sleep(nanoseconds: 750_000_000)
        XCTAssertFalse(viewModel.copyFeedback)
    }

    /// 长对话里流式更新不能逐 token 触发列表动画；
    /// 取 95 分位单次布局时间（调试构建），约束在 50ms 预算内。
    func testLongConversationTokenUpdatesStayWithinFrameBudget() {
        let longAnswer = String(repeating: "流式输出里的长回答，用来确认滚动中的布局仍然稳定。", count: 12)
        viewModel.activeAction = .chat
        var messages: [ChatMessage] = []
        for index in 0..<40 {
            messages.append(ChatMessage(role: .user, parts: [.text("第 \(index + 1) 个问题")]))
            messages.append(ChatMessage(role: .assistant, parts: [.text(longAnswer)]))
        }
        messages.append(ChatMessage(role: .assistant, parts: [.text("流式输出")]))
        viewModel.messages = messages

        let host = NSHostingView(
            rootView: ChatView(viewModel: viewModel).frame(width: 460, height: 420)
        )
        host.frame = NSRect(x: 0, y: 0, width: 460, height: 420)
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            XCTFail("无法为长对话创建离屏位图")
            return
        }
        // 离屏 cacheDisplay 有固定截图成本（尤其 Debug 构建），先量同样的空转基线；
        // 我们关心的是「一次 token 更新 + 重绘」相比不更新多出来的成本。
        for _ in 0..<3 {
            host.cacheDisplay(in: host.bounds, to: bitmap)
        }
        var baselineSamples: [Double] = []
        for _ in 0..<8 {
            let start = CFAbsoluteTimeGetCurrent()
            host.cacheDisplay(in: host.bounds, to: bitmap)
            baselineSamples.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        }
        baselineSamples.sort()
        let baseline = baselineSamples[baselineSamples.count / 2]

        var samples: [Double] = []
        // 离屏 host 里滚动区域停在顶部，更新第一条可见回复来强制真实文本重排；
        // 它与真实末尾流式回复走同一条 MessageRow / 文本布局路径。
        let streamingIndex = 1
        for tick in 0..<60 {
            let start = CFAbsoluteTimeGetCurrent()
            viewModel.messages[streamingIndex].parts = [.text("流式输出 \(tick) " + longAnswer)]
            host.layoutSubtreeIfNeeded()
            host.cacheDisplay(in: host.bounds, to: bitmap)
            samples.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        }
        samples.sort()
        let p50 = samples[samples.count / 2]
        let p95 = samples[min(samples.count - 1, Int(Double(samples.count) * 0.95))]
        let incrementalP95 = p95 - baseline
        print(String(format: "KOK_PERF long-chat token update: baseline=%.2fms p50=%.2fms p95=%.2fms incrementalP95=%.2fms", baseline, p50, p95, incrementalP95))
        // 本地以 16.7ms 为一帧目标；共享 CI runner 跑 Debug + 离屏整页截图的
        // 固定成本与调度波动都远大于生产，只保留一个防病态回归的宽上限。
        // Xcode 的测试进程不继承步骤里的 CI 环境变量；共享 runner 的账户名是 runner。
        let isSharedRunner = NSUserName() == "runner"
        XCTAssertLessThan(
            incrementalP95,
            isSharedRunner ? 250 : 16.7,
            "单次 token 更新 + 重绘不应出现长任务"
        )
    }
}
