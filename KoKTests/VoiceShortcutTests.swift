//
//  VoiceShortcutTests.swift
//  KoKTests
//
//  语音输入快捷键的持久化与旧设置迁移；不触碰真实 UserDefaults / 全局监听。
//

import XCTest
import AppKit
import HotKey

@MainActor
final class VoiceShortcutTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "KoKTests-voice-shortcut-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    func testFreshInstallDefaultsToFn() {
        XCTAssertEqual(VoiceShortcutManager.loadShortcut(from: defaults), .functionKey)
        XCTAssertEqual(VoiceShortcutManager.loadShortcut(from: defaults).displayString, "Fn")
    }

    func testLegacyDisabledFnMigratesToUnset() {
        defaults.set(false, forKey: "voice_typing_fn_enabled")
        XCTAssertEqual(VoiceShortcutManager.loadShortcut(from: defaults), .none)
    }

    func testStoredHotKeyRoundTrips() {
        defaults.set(Int(Key.space.carbonKeyCode), forKey: "voice_input_shortcut_keycode")
        defaults.set(NSEvent.ModifierFlags.option.rawValue, forKey: "voice_input_shortcut_modifiers")

        let loaded = VoiceShortcutManager.loadShortcut(from: defaults)
        XCTAssertEqual(loaded, .hotKey(.space, [.option]))
        XCTAssertEqual(loaded.displayString, "⌥Space")
        XCTAssertTrue(loaded.isEnabled)
    }

    func testIgnoringEmptyCustomPairFallsBackToLegacySetting() {
        defaults.set(0, forKey: "voice_input_shortcut_keycode")
        defaults.set(0, forKey: "voice_input_shortcut_modifiers")
        defaults.set(true, forKey: "voice_typing_fn_enabled")
        XCTAssertEqual(VoiceShortcutManager.loadShortcut(from: defaults), .functionKey)
        defaults.set(false, forKey: "voice_typing_fn_enabled")
        XCTAssertEqual(VoiceShortcutManager.loadShortcut(from: defaults), .none)
    }

    func testZeroKeyCodeWithOptionIsARealShortcut() {
        defaults.set(0, forKey: "voice_input_shortcut_keycode")
        defaults.set(NSEvent.ModifierFlags.option.rawValue, forKey: "voice_input_shortcut_modifiers")
        XCTAssertEqual(VoiceShortcutManager.loadShortcut(from: defaults), .hotKey(.a, .option))
    }
}
