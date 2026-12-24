//
//  VoiceHUDLayoutTests.swift
//  KoKTests
//
//  语音输入 HUD 的实时预览不能停在固定的三行；
//  短内容保持紧凑胶囊的最小高度，长内容按行数长高。
//

import XCTest
import AppKit
import SwiftUI

@MainActor
final class VoiceHUDLayoutTests: XCTestCase {
    func testShortTranscriptKeepsMinimumHeight() {
        let host = makeHUDHost(transcript: "短句")
        XCTAssertEqual(host.fittingSize.height, VoiceTypingHUDMetrics.minHeight, accuracy: 1)
    }

    func testLongTranscriptGrowsInsteadOfStoppingAtThreeLines() {
        let transcript = String(
            repeating: "这是一段较长的实时转写示例，用来检查预览框会不会随内容长高。",
            count: 4
        )
        let host = makeHUDHost(transcript: transcript)
        XCTAssertGreaterThan(host.fittingSize.height, 160)
    }

    func testLongTranscriptReportsGrownHeightToPanel() {
        let transcript = String(
            repeating: "这是一段较长的实时转写示例，用来检查预览框会不会随内容长高。",
            count: 4
        )
        var reported: [CGFloat] = []
        let host = makeHUDHost(transcript: transcript) { reported.append($0) }
        host.layoutSubtreeIfNeeded()
        if !reported.contains(where: { $0 > 160 }) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(reported.contains(where: { $0 > 160 }))
    }

    func testInitialFnPhaseSkipsAuthorizationWhenAlreadyAuthorized() {
        XCTAssertEqual(
            VoiceTypingController.initialPhase(needsPermission: false),
            .preparing
        )
        XCTAssertEqual(
            VoiceTypingController.initialPhase(needsPermission: true),
            .requestingPermission
        )
    }

    private func makeHUDHost(
        transcript: String,
        onHeightChange: ((CGFloat) -> Void)? = nil
    ) -> NSHostingView<VoiceTypingHUDView> {
        let model = VoiceTypingHUDModel()
        model.phase = .listening
        model.finishHint = "松开后落入当前光标"
        let service = VoiceInputService()
        service.debugConfigure(transcript: transcript, level: 0.5)
        let host = NSHostingView(
            rootView: VoiceTypingHUDView(model: model, voice: service, onHeightChange: onHeightChange)
        )
        host.layoutSubtreeIfNeeded()
        return host
    }
}
