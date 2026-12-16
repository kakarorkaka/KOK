//
//  StatusToastTests.swift
//  KoKTests
//
//  状态栏图标闪动结束后必须恢复成当前图标，不能写死成旧图标。
//

import AppKit
import XCTest

@MainActor
final class StatusToastTests: XCTestCase {
    func testFlashStatusIconRestoresTheOriginalImage() async {
        let button = NSStatusBarButton(
            frame: NSRect(x: 0, y: 0, width: 24, height: 24)
        )
        let original = NSImage(
            systemSymbolName: "waveform",
            accessibilityDescription: "KoK"
        )!
        original.isTemplate = true
        button.image = original

        let toast = StatusToast.shared
        let previousAnchor = toast.anchor
        toast.anchor = { button }
        defer { toast.anchor = previousAnchor }

        toast.flashStatusIcon(seconds: 0.01)
        try? await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertTrue(button.image === original)
        XCTAssertTrue(button.image?.isTemplate == true)
    }
}
