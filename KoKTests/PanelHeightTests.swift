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
                current: panel.frame.height, overflow: count == 1 ? 0 : 900)
            controller.setPanelHeight(height, animated: false)
            panel.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(panel.frame.width, 480)
            XCTAssertEqual(panel.frame.height, count == 1 ? 220 : 420)
        }
    }

    func testShortResultStaysCompact() {
        XCTAssertEqual(
            ChatPanelController.translationTargetHeight(current: 240, overflow: 0),
            240
        )
    }

    func testResultGrowsByOverflow() {
        XCTAssertEqual(
            ChatPanelController.translationTargetHeight(current: 240, overflow: 80),
            320
        )
    }

    func testResultStopsAtConversationHeight() {
        XCTAssertEqual(
            ChatPanelController.translationTargetHeight(current: 240, overflow: 600),
            420
        )
        XCTAssertEqual(
            ChatPanelController.translationTargetHeight(current: 380, overflow: 200),
            420
        )
    }

    func testManuallyLargerWindowIsNotShrunk() {
        XCTAssertEqual(
            ChatPanelController.translationTargetHeight(current: 500, overflow: 80),
            500
        )
    }

    func testHeightStartsAtCompactWhenCurrentIsSmaller() {
        XCTAssertEqual(
            ChatPanelController.translationTargetHeight(current: 200, overflow: 20),
            240
        )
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
