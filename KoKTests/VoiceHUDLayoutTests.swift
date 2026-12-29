//
//  VoiceHUDLayoutTests.swift
//  KoKTests
//
//  语音输入 HUD 的实时预览不能停在固定的三行；
//  短内容保持紧凑的最小高度，长内容有界长高，元数据与实时音量不能撑坏布局。
//

import XCTest
import AppKit
import SwiftUI

@MainActor
final class VoiceHUDLayoutTests: XCTestCase {
    // 模拟应用中由控制器长期持有的服务，避开 XCTest 中 Swift isolated deinit 的崩溃。
    private static let meterService = VoiceInputService()
    private static let meterModel = VoiceTypingHUDModel()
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

    func testVeryLongTranscriptAndMetadataStayWithinHUDBounds() {
        let transcript = String(
            repeating: "这是一段很长且没有空格的连续转写内容用来检查预览不会把面板撑出屏幕。",
            count: 300
        )
        let host = makeHUDHost(
            transcript: transcript,
            level: 1,
            targetAppName: String(repeating: "很长的目标应用名称", count: 24),
            finishHint: String(repeating: "松开后落入当前光标，不会自动发送。", count: 16)
        )
        let size = host.fittingSize

        XCTAssertEqual(size.width, VoiceTypingHUDMetrics.width, accuracy: 0.5)
        XCTAssertLessThanOrEqual(size.height, VoiceTypingHUDMetrics.maxHeight + 0.5)
        XCTAssertGreaterThan(size.height, VoiceTypingHUDMetrics.minHeight)
    }

    func testLongTargetAndHintStayOnOneLineWithoutGrowingHeight() {
        let host = makeHUDHost(
            transcript: "短句",
            targetAppName: String(repeating: "很长的目标应用名称", count: 24),
            finishHint: String(repeating: "松开后落入当前光标，不会自动发送。", count: 16)
        )

        XCTAssertEqual(host.fittingSize.width, VoiceTypingHUDMetrics.width, accuracy: 0.5)
        XCTAssertEqual(host.fittingSize.height, VoiceTypingHUDMetrics.minHeight, accuracy: 1)
    }

    func testAudioLevelMappingFollowsLiveMeterValues() {
        let quiet = VoiceTypingHUDAudioLevel.barHeights(level: 0)
        let loud = VoiceTypingHUDAudioLevel.barHeights(level: 1)

        XCTAssertEqual(quiet.count, 5)
        XCTAssertEqual(loud.count, 5)
        for (quietHeight, loudHeight) in zip(quiet, loud) {
            XCTAssertLessThan(quietHeight, loudHeight)
        }
        XCTAssertEqual(loud[2], 24, accuracy: 0.001)
        XCTAssertEqual(loud[1], loud[3], accuracy: 0.001)
        XCTAssertEqual(VoiceTypingHUDAudioLevel.normalized(.nan), 0)
        XCTAssertEqual(VoiceTypingHUDAudioLevel.normalized(.infinity), 0)
        XCTAssertEqual(VoiceTypingHUDAudioLevel.normalized(-0.5), 0)
        XCTAssertEqual(VoiceTypingHUDAudioLevel.normalized(1.5), 1)
    }

    func testDisplayedAudioLevelUsesServiceValue() {
        let model = Self.meterModel
        let service = Self.meterService
        service.debugConfigure(transcript: "短句", level: 0.82)
        let view = VoiceTypingHUDView(model: model, voice: service)

        XCTAssertEqual(view.displayedAudioLevel, 0.82, accuracy: 0.001)
        service.debugConfigure(transcript: "短句", level: 0.17)
        XCTAssertEqual(view.displayedAudioLevel, 0.17, accuracy: 0.001)
    }

    func testChangingAudioLevelDoesNotResizeHUD() {
        let quiet = makeHUDHost(transcript: "短句", level: 0)
        let loud = makeHUDHost(transcript: "短句", level: 1)

        XCTAssertEqual(quiet.fittingSize.width, VoiceTypingHUDMetrics.width, accuracy: 0.5)
        XCTAssertEqual(loud.fittingSize.width, VoiceTypingHUDMetrics.width, accuracy: 0.5)
        XCTAssertEqual(quiet.fittingSize.height, loud.fittingSize.height, accuracy: 0.5)
        XCTAssertEqual(loud.fittingSize.height, VoiceTypingHUDMetrics.minHeight, accuracy: 1)
    }

    func testInterruptedStateIsExplicitInAccessibilityText() {
        let normalKey = VoiceTypingHUDAccessibility.announcementKey(
            phase: .listening,
            interrupted: false
        )
        let interruptedKey = VoiceTypingHUDAccessibility.announcementKey(
            phase: .listening,
            interrupted: true
        )
        XCTAssertNotEqual(normalKey, interruptedKey)
        XCTAssertEqual(interruptedKey, "识别中断")

        XCTAssertEqual(
            VoiceTypingHUDAccessibility.label(status: "识别中断", primary: "未收到转写"),
            "识别中断，未收到转写"
        )
        XCTAssertEqual(
            VoiceTypingHUDAccessibility.value(
                hint: "结束后核对文字，不会自动插入",
                targetAppName: "备忘录"
            ),
            "结束后核对文字，不会自动插入，目标 备忘录"
        )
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
        level: CGFloat = 0.5,
        phase: VoiceTypingPhase = .listening,
        targetAppName: String = "",
        finishHint: String = "松开后落入当前光标",
        onHeightChange: ((CGFloat) -> Void)? = nil
    ) -> NSHostingView<VoiceTypingHUDView> {
        let model = VoiceTypingHUDModel()
        model.phase = phase
        model.targetAppName = targetAppName
        model.finishHint = finishHint
        let service = VoiceInputService()
        service.debugConfigure(transcript: transcript, level: level)
        let host = NSHostingView(
            rootView: VoiceTypingHUDView(model: model, voice: service, onHeightChange: onHeightChange)
        )
        host.layoutSubtreeIfNeeded()
        return host
    }
}
