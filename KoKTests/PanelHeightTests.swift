//
//  PanelHeightTests.swift
//  KoKTests
//
//  翻译态按内容长高的边界：从紧凑高度开始，最高只到对话态高度；
//  用户手动拉得比对话态更高时保持原高度，不自动缩回。
//

import XCTest

@MainActor
final class PanelHeightTests: XCTestCase {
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
            ChatPanelController.translationTargetHeight(current: 220, overflow: 20),
            260
        )
    }
}
