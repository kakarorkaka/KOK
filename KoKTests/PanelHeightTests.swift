//
//  PanelHeightTests.swift
//  KoKTests
//
//  翻译态按内容长高的边界：从紧凑高度开始，最高只到对话态高度；
//  用户手动拉得比对话态更高时保持原高度，不自动缩回。
//

import AppKit
import XCTest

@MainActor
final class PanelHeightTests: XCTestCase {
    // 与其它离屏渲染测试相同，避免在 XCTest 退出当前异步用例时析构 NSHostingView。
    private static var retained: [ChatPanelController] = []

    func testActualPanelSettlesAtShortLongAndShortAgain() async throws {
        _ = NSApplication.shared
        let controller = ChatPanelController()
        Self.retained.append(controller)
        let panel = try XCTUnwrap(controller.panel)
        let model = controller.viewModel
        model.activeAction = .translate
        controller.resizeForTranslation()
        for count in [1, 140, 1] {
            model.messages = [ChatMessage(role: .assistant,
                parts: [.text(String(repeating: "周五见。", count: count))],
                transformSource: "Friday", transformActionId: ChatAction.translate.rawValue)]
            model.adoptLatestTransformCardAsCurrent()
            let host = try XCTUnwrap(panel.contentView)
            for _ in 0..<12 {
                // 离屏 NSHostingView 不会像可见窗口那样自动绘制下一帧。
                host.needsLayout = true
                host.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                try await Task.sleep(for: .milliseconds(45))
            }
            if count == 1 {
                XCTAssertGreaterThanOrEqual(panel.frame.height, 168)
                XCTAssertLessThan(panel.frame.height, 205)
            } else {
                XCTAssertEqual(panel.frame.height, 420, accuracy: 1)
            }
        }
    }

    func testTranslationResetsOversizedChatFrameAndWrapsContent() throws {
        _ = NSApplication.shared
        let controller = ChatPanelController()
        let panel = try XCTUnwrap(controller.panel)
        let model = controller.viewModel
        model.activeAction = .translate
        for count in [1, 100, 1] {
            panel.setContentSize(NSSize(width: 659, height: 980))
            controller.resizeForTranslation()
            model.messages = [ChatMessage(role: .assistant,
                parts: [.text(String(repeating: "测试译文。", count: count))],
                transformSource: "Sample", transformActionId: ChatAction.translate.rawValue)]
            model.adoptLatestTransformCardAsCurrent()
            panel.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(panel.frame.size, NSSize(width: 480, height: 220))
            let height = ChatPanelController.translationTargetHeight(
                current: panel.frame.height, measured: count == 1 ? 160 : 900, manual: false)
            controller.setPanelHeight(height, animated: false)
            panel.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(panel.frame.width, 480)
            XCTAssertEqual(panel.frame.height, count == 1 ? 168 : 420)
        }
    }

    func testShortResultStaysCompact() {
        XCTAssertEqual(
            ChatPanelController.translationTargetHeight(current: 420, measured: 165, manual: false),
            168
        )
    }

    func testMeasuredHeightRoundsUpWithoutCompoundingDuringAnimation() {
        XCTAssertEqual(
            ChatPanelController.translationTargetHeight(current: 240, measured: 319.2, manual: false),
            320
        )
    }

    func testResultStopsAtConversationHeight() {
        XCTAssertEqual(
            ChatPanelController.translationTargetHeight(current: 240, measured: 600, manual: false),
            420
        )
        XCTAssertEqual(
            ChatPanelController.translationTargetHeight(current: 380, measured: 580, manual: false),
            420
        )
    }

    func testManuallyLargerWindowIsNotShrunk() {
        XCTAssertEqual(
            ChatPanelController.translationTargetHeight(current: 500, measured: 180, manual: true),
            500
        )
    }

    func testInvalidMeasurementsKeepExistingHeight() {
        for value: CGFloat in [0, -1, .nan, .infinity] {
            XCTAssertEqual(ChatPanelController.translationTargetHeight(current: 210, measured: value, manual: false), 210)
        }
    }

    func testFirstTextKeyAndPasteOpenQuestionButNavigationAndCommandsDoNot() {
        XCTAssertTrue(ChatPanelController.startsQuestion(keyCode: 0, modifiers: [], characters: "a"))
        XCTAssertTrue(ChatPanelController.startsQuestion(keyCode: 0, modifiers: [.shift], characters: "问"))
        XCTAssertTrue(ChatPanelController.startsQuestion(keyCode: 9, modifiers: [.command], characters: "v"))
        for (key, chars) in [(8, "c"), (15, "r"), (36, "\r"), (0, "a")] {
            XCTAssertFalse(ChatPanelController.startsQuestion(keyCode: UInt16(key), modifiers: [.command], characters: chars))
        }
        for key in ["\r", "\t", "\u{F701}", "\u{1B}", "\u{7F}"] {
            XCTAssertFalse(ChatPanelController.startsQuestion(keyCode: 0, modifiers: [], characters: key))
        }
    }

    func testTypedQuestionPreservesDraftAndUsesCurrentTranslationOnce() async {
        let model = ChatViewModel()
        model.activeAction = .translate
        model.messages = [ChatMessage(role: .assistant, parts: [.text("周五见。")],
            transformSource: "See you Friday.", transformActionId: ChatAction.translate.rawValue)]
        model.adoptLatestTransformCardAsCurrent()
        model.input = "问"
        model.beginTypedQuestion()
        XCTAssertEqual(model.activeAction, .chat)
        XCTAssertEqual(model.input, "问")
        XCTAssertTrue(model.context?.text?.contains("See you Friday.") == true)
        let capture = model.context?.text
        model.beginTypedQuestion()
        XCTAssertEqual(model.context?.text, capture)
    }

    func testDictationFallbackPreservesUnsentDraft() {
        XCTAssertEqual(ChatPanelController.appendingDictation("识别结果", to: ""), "识别结果")
        XCTAssertEqual(ChatPanelController.appendingDictation("识别结果", to: "草稿"), "草稿\n识别结果")
        XCTAssertEqual(ChatPanelController.appendingDictation("识别结果", to: "草稿\n"), "草稿\n识别结果")
    }
}
