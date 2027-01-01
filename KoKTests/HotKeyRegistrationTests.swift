//
//  HotKeyRegistrationTests.swift
//  KoKTests
//
//  快捷键「录制 → 暂停全部 → 只重建一个」这条链路，
//  原先会让其它全局快捷键在本次运行内静默失效。
//
//  系统侧用假的 HotKeySystem：只记账，不真的去抢系统的 ⌘2 / ⌘3 / ⌥C
// （用户正在运行的 KoK 已经占着它们）。
//

import XCTest
import AppKit
import HotKey

/// 标 @MainActor：工程开了 SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor，
/// HotKeyManager 因此是 MainActor 隔离的；在非隔离的测试方法里创建并释放它，
/// 会在隔离析构时撞上运行时问题。
@MainActor
final class HotKeyRegistrationTests: XCTestCase {

    /// 假的已注册热键：只记录自己是不是被注销了
    final class FakeHotKey: HotKeyHandle {
        var keyDownHandler: (() -> Void)?
        var keyUpHandler: (() -> Void)?
        var isPaused = false

        let key: Key
        let modifiers: NSEvent.ModifierFlags

        init(key: Key, modifiers: NSEvent.ModifierFlags) {
            self.key = key
            self.modifiers = modifiers
        }

        /// 模拟系统派发热键：已暂停的 handle 不会再收到回调
        /// （与 HotKeysController.handleCarbonEvent 里的 isPaused 判断一致）。
        func pressDown() {
            guard !isPaused else { return }
            keyDownHandler?()
        }

        func pressUp() {
            guard !isPaused else { return }
            keyUpHandler?()
        }
    }

    /// 回调里改的计数：闭包按值捕获局部变量，用引用类型才看得见改动。
    /// 标 nonisolated：默认 MainActor 隔离的类在同步测试方法结束时释放，
    /// 会撞上隔离析构的运行时问题（同 HotKeyManager）。
    nonisolated final class CallCounter {
        private(set) var count = 0
        func fire() { count += 1 }
    }

    final class FakeSystem: HotKeySystem {
        private(set) var made: [FakeHotKey] = []

        func makeHotKey(key: Key, modifiers: NSEvent.ModifierFlags) -> HotKeyHandle {
            let handle = FakeHotKey(key: key, modifiers: modifiers)
            made.append(handle)
            return handle
        }
    }

    /// HotKeyManager 是默认 MainActor 隔离的类。XCTest 的同步方法里没有 task 上下文，
    /// 方法结束时释放它会撞上隔离析构的运行时问题（swift_task_deinitOnExecutorImpl）。
    /// 这些测试只需要一个活着的实例，所以让它们活到进程结束。
    private static var retainedManagers: [HotKeyManager] = []

    private let domain = "KoKTests-hotkeys-\(UUID().uuidString)"
    private lazy var preferences = UserDefaults(suiteName: domain)!

    override func tearDown() async throws {
        preferences.removePersistentDomain(forName: domain)
        try await super.tearDown()
    }

    private func makeManager(_ system: FakeSystem) -> HotKeyManager {
        let manager = HotKeyManager(system: system, defaults: preferences)
        Self.retainedManagers.append(manager)
        return manager
    }

    private func saved(_ action: HotKeyAction, key: Key, modifiers: NSEvent.ModifierFlags) {
        preferences.set(Int(key.carbonKeyCode), forKey: "shortcut_\(action.rawValue)_keycode")
        preferences.set(Int(modifiers.rawValue), forKey: "shortcut_\(action.rawValue)_modifiers")
    }

    func testFreshInstallNeverClaimsOptionalKeysEvenAfterRestart() {
        for _ in 0..<2 {
            let system = FakeSystem()
            let manager = makeManager(system)
            XCTAssertEqual(HotKeyAction.primary, [.translate, .chat])
            XCTAssertEqual(system.made.map(\.key), [.two, .three])
            XCTAssertEqual(Set(manager.activeShortcuts.keys), [.translate, .chat])
            for action in [HotKeyAction.screenshot, .speak] {
                XCTAssertNil(action.defaultShortcut)
                XCTAssertNil(manager.shortcut(for: action))
                XCTAssertTrue(manager.disabledActions.contains(action))
                XCTAssertNil(preferences.object(forKey: "shortcut_\(action.rawValue)_keycode"))
                XCTAssertNil(preferences.object(forKey: "shortcut_\(action.rawValue)_modifiers"))
            }
            XCTAssertTrue(manager.conflictedActions.isEmpty)
        }
    }

    func testUpgradingKeepsBothSavedAndDisabledOptionalShortcuts() {
        saved(.screenshot, key: .c, modifiers: .option)
        saved(.speak, key: .j, modifiers: [.option, .shift])
        preferences.set(["speak"], forKey: HotKeyManager.disabledKey)
        for _ in 0..<2 {
            let system = FakeSystem()
            let manager = makeManager(system)
            XCTAssertEqual(manager.questionKeyLabel, "⌘3")
            XCTAssertEqual(manager.activeShortcuts[.screenshot]?.displayString, "⌥C")
            XCTAssertEqual(manager.shortcut(for: .speak)?.displayString, "⌥⇧J")
            XCTAssertNil(manager.activeShortcuts[.speak])
            XCTAssertEqual(system.made.map(\.key), [.two, .three, .c])
        }
    }

    func testOptionalKeyCanBeReusedWithoutAnInvisibleCollision() {
        let system = FakeSystem()
        let manager = makeManager(system)
        XCTAssertEqual(manager.assignShortcut(.screenshot, key: .c, modifiers: .option), .applied)
        XCTAssertNotNil(manager.activeShortcuts[.screenshot])
        manager.setEnabled(false, for: .screenshot)
        XCTAssertNil(manager.activeShortcuts[.screenshot])
        XCTAssertEqual(manager.assignShortcut(.translate, key: .c, modifiers: .option), .applied)
        manager.setEnabled(true, for: .screenshot)
        XCTAssertTrue(manager.disabledActions.contains(.screenshot))
        XCTAssertTrue(manager.conflictedActions.contains(.screenshot))
        XCTAssertEqual(manager.activeShortcuts[.translate]?.displayString, "⌥C")
        XCTAssertEqual(system.made.filter { !$0.isPaused && $0.key == .c }.count, 1)
        XCTAssertEqual(manager.assignShortcut(.screenshot, key: .x, modifiers: [.control, .option]), .applied)
        XCTAssertEqual(makeManager(FakeSystem()).activeShortcuts[.screenshot]?.displayString, "⌃⌥X")
    }

    func testOptInCannotStealCustomActionOrQuestionKey() {
        let system = FakeSystem()
        let manager = makeManager(system)
        manager.actionShortcutOwner = { $0.key == .l ? "朗读笔记" : nil }
        for action in [HotKeyAction.speak, .screenshot] {
            for (key, flags) in [(Key.l, NSEvent.ModifierFlags.option), (.three, .command)] {
                guard case .rejected = manager.assignShortcut(action, key: key, modifiers: flags)
                else { return XCTFail("不能覆盖使用中的快捷键") }
            }
            XCTAssertTrue(manager.disabledActions.contains(action))
            XCTAssertNil(manager.shortcut(for: action))
        }
        XCTAssertEqual(system.made.count, 2)
    }

    // MARK: - 改完一个键，其它动作立即可用

    func testDisablingBuiltinSurvivesRestartAndRecording() throws {
        let system = FakeSystem()
        let manager = makeManager(system)
        let previous = try XCTUnwrap(manager.shortcut(for: .translate))
        manager.setEnabled(false, for: .translate)
        manager.pause()
        manager.resume()
        XCTAssertEqual(system.made.filter { !$0.isPaused }.count, HotKeyAction.primary.count - 1)
        let restarted = makeManager(FakeSystem())
        XCTAssertTrue(restarted.disabledActions.contains(.translate))
        restarted.setEnabled(true, for: .translate)
        XCTAssertFalse(restarted.disabledActions.contains(.translate))
        XCTAssertTrue(restarted.shortcut(for: .translate)?.isSame(as: previous) == true)
    }

    func testRecordingOneShortcutRestoresTheOthers() {
        let system = FakeSystem()
        let manager = makeManager(system)

        let expectedCount = HotKeyAction.primary.count
        XCTAssertEqual(system.made.count, expectedCount, "每个动作各注册一次")
        XCTAssertTrue(system.made.allSatisfy { !$0.isPaused }, "初始都应该在册")

        manager.beginRecording(.translate)
        XCTAssertTrue(system.made.allSatisfy { $0.isPaused }, "录制期间全部注销")

        manager.register(.translate, key: .t, modifiers: [.option])

        let live = system.made.filter { !$0.isPaused }
        XCTAssertEqual(live.count, expectedCount, "改完一个键，其它动作必须立即恢复可用")
        XCTAssertEqual(manager.shortcut(for: .translate)?.displayString, "⌥T")
    }

    // MARK: - 取消录制：所有键全部恢复，而且恢复的是原键

    func testCancellingRecordingRestoresEveryShortcut() {
        let system = FakeSystem()
        let manager = makeManager(system)

        manager.beginRecording(.chat)
        XCTAssertTrue(system.made.allSatisfy { $0.isPaused })

        XCTAssertTrue(manager.endRecording(), "正在录制时结束录制应当返回 true")
        XCTAssertTrue(system.made.allSatisfy { !$0.isPaused }, "取消后所有键都要恢复")
        XCTAssertEqual(system.made.count, HotKeyAction.primary.count, "取消不会新建热键——恢复的是原键")

        XCTAssertFalse(manager.endRecording(), "没在录制时是空操作")
    }

    // MARK: - 超时自动放弃：真的跑一遍「超时 → 结束录制 → 恢复热键」这条链

    func testRecordingIsAbandonedAfterTheTimeoutAndRestoresHotKeys() async throws {
        XCTAssertEqual(HotKeyManager.recordingAutoAbandonSeconds, 15, "默认超时 15 秒")

        let system = FakeSystem()
        let manager = makeManager(system)

        manager.beginRecording(.translate, autoAbandonAfter: 0.05)
        XCTAssertTrue(manager.isRecording)
        XCTAssertTrue(system.made.allSatisfy { $0.isPaused }, "录制期间全部注销")

        try await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertFalse(manager.isRecording, "超时后应当自动放弃录制")
        XCTAssertTrue(system.made.allSatisfy { !$0.isPaused }, "超时放弃后所有热键都要恢复")
        XCTAssertEqual(system.made.count, HotKeyAction.primary.count, "放弃不会新建热键——恢复的是原键")
    }

    // MARK: - 同一时刻只允许一个录制器

    func testStartingAnotherRecordingEndsThePreviousOne() {
        let system = FakeSystem()
        let manager = makeManager(system)

        let oldEnded = CallCounter()
        manager.beginRecording(.translate, autoAbandonAfter: 5) { oldEnded.fire() }
        XCTAssertEqual(oldEnded.count, 0)

        manager.beginRecording(.chat, autoAbandonAfter: 5)

        XCTAssertEqual(oldEnded.count, 1, "进入新的录制必须先结束掉上一个，并通知它退出录制态")
        XCTAssertEqual(manager.recordingAction, .chat)
        XCTAssertTrue(system.made.allSatisfy { $0.isPaused })

        // 旧录制器收尾时不能误伤已经接管的新录制器
        XCTAssertFalse(manager.endRecording(.translate), "已经轮到别的动作录制，旧录制器收尾应当是空操作")
        XCTAssertEqual(manager.recordingAction, .chat)
        XCTAssertEqual(oldEnded.count, 1, "旧录制器的结束回调只能触发一次")

        XCTAssertTrue(manager.endRecording(.chat))
        XCTAssertTrue(system.made.allSatisfy { !$0.isPaused })
        XCTAssertEqual(oldEnded.count, 1, "新录制收尾不该再触发旧录制器的回调")
    }

    // MARK: - 暂停 / 恢复本身

    func testScreenshotSelectionPreservesOnlyQuestionKeyAndItsRelease() throws {
        let system = FakeSystem()
        let manager = makeManager(system)
        let down = CallCounter()
        let up = CallCounter()
        manager.handlers[.chat] = { down.fire() }
        manager.releaseHandlers[.chat] = { up.fire() }
        manager.pause(keepingChat: true)
        let active = system.made.filter { !$0.isPaused }
        XCTAssertEqual(active.count, 1)
        let chat = try XCTUnwrap(active.first)
        XCTAssertEqual(chat.key, manager.shortcut(for: .chat)?.key)
        chat.pressDown()
        manager.resume()
        chat.pressUp()
        XCTAssertEqual(down.count, 1)
        XCTAssertEqual(up.count, 1)
        XCTAssertTrue(system.made.allSatisfy { !$0.isPaused })
    }

    func testPauseAndResumeCoverEveryAction() {
        let system = FakeSystem()
        let manager = makeManager(system)

        manager.pause()
        XCTAssertEqual(system.made.filter(\.isPaused).count, HotKeyAction.primary.count)

        manager.resume()
        XCTAssertEqual(system.made.filter(\.isPaused).count, 0)
    }

    // MARK: - 重新注册截图快捷键：旧 handle 退休，暂停/恢复只作用于当前 handle

    func testReplacingScreenshotShortcutRetiresTheOldHandle() throws {
        saved(.screenshot, key: .c, modifiers: .option)
        let system = FakeSystem()
        let manager = makeManager(system)

        let initial = try XCTUnwrap(manager.shortcut(for: .screenshot))
        XCTAssertEqual(initial.displayString, "⌥C", "测试起点应是旧版保存的截图键")
        let old = try XCTUnwrap(system.made.first {
            $0.key.carbonKeyCode == initial.key.carbonKeyCode
                && $0.modifiers == initial.modifiers
        })
        XCTAssertFalse(old.isPaused, "替换前旧 handle 仍在册")

        let downCount = CallCounter()
        let upCount = CallCounter()
        manager.handlers[.screenshot] = { downCount.fire() }
        manager.releaseHandlers[.screenshot] = { upCount.fire() }

        manager.register(.screenshot, key: .q, modifiers: [.option])
        let replacement = try XCTUnwrap(system.made.last)
        XCTAssertEqual(system.made.count, HotKeyAction.primary.count + 2)
        XCTAssertTrue(old.isPaused, "重新注册后旧 handle 必须从系统注销")
        XCTAssertFalse(replacement.isPaused, "新 handle 必须立即生效")
        XCTAssertEqual(manager.shortcut(for: .screenshot)?.displayString, "⌥Q")

        old.pressDown()
        old.pressUp()
        XCTAssertEqual(downCount.count, 0, "旧 handle 的按下回调不能再触发")
        XCTAssertEqual(upCount.count, 0, "旧 handle 的松开回调不能再触发")

        manager.pause()
        for handle in system.made {
            handle.pressDown()
            handle.pressUp()
        }
        XCTAssertEqual(downCount.count, 0, "暂停时按下不应响应")
        XCTAssertEqual(upCount.count, 0, "暂停时松开不应响应")

        manager.resume()
        XCTAssertTrue(old.isPaused, "恢复不能把已被替换的旧 handle 重新注册回来")
        for handle in system.made {
            handle.pressDown()
            handle.pressUp()
        }
        XCTAssertEqual(downCount.count, 1, "恢复后只有新键的按下回调响应")
        XCTAssertEqual(upCount.count, 1, "恢复后只有新键的松开回调响应")
    }

    // MARK: - ⌥Q 保存后重建 manager 仍生效

    func testSavedScreenshotShortcutSurvivesManagerRecreation() throws {
        let firstSystem = FakeSystem()
        let first = makeManager(firstSystem)

        XCTAssertEqual(first.assignShortcut(.screenshot, key: .q, modifiers: [.option]), .applied)
        XCTAssertEqual(first.shortcut(for: .screenshot)?.displayString, "⌥Q")

        let defaults = preferences
        XCTAssertEqual(
            defaults.integer(forKey: "shortcut_screenshot_keycode"),
            Int(Key.q.carbonKeyCode),
            "注册后按键码应写入 UserDefaults"
        )
        XCTAssertEqual(
            defaults.integer(forKey: "shortcut_screenshot_modifiers"),
            Int(NSEvent.ModifierFlags.option.intersection(.deviceIndependentFlagsMask).rawValue),
            "注册后修饰键应写入 UserDefaults"
        )

        let secondSystem = FakeSystem()
        let recreated = makeManager(secondSystem)
        let restored = try XCTUnwrap(recreated.shortcut(for: .screenshot))
        XCTAssertEqual(restored.displayString, "⌥Q", "重新创建 manager 后应读回保存的 ⌥Q")
        XCTAssertEqual(restored.key.carbonKeyCode, Key.q.carbonKeyCode)
        XCTAssertEqual(
            restored.modifiers.intersection(.deviceIndependentFlagsMask),
            [.option]
        )
        XCTAssertEqual(secondSystem.made.count, HotKeyAction.primary.count + 1)
        let restoredHandle = try XCTUnwrap(secondSystem.made.first {
            $0.key.carbonKeyCode == Key.q.carbonKeyCode
                && $0.modifiers.intersection(.deviceIndependentFlagsMask) == [.option]
        })
        XCTAssertFalse(restoredHandle.isPaused, "重建后保存的快捷键应在册")
    }

    func testScreenshotCannotStealCloseOrQuitOrBeChangedByOtherRecorders() {
        let system = FakeSystem()
        let manager = makeManager(system)
        XCTAssertEqual(manager.assignShortcut(.screenshot, key: .q, modifiers: [.option]), .applied)
        for key in [Key.q, .w] {
            guard case .rejected = manager.assignShortcut(.screenshot, key: key, modifiers: .command) else {
                return XCTFail("不能让截图抢走关闭和退出")
            }
        }
        guard case .rejected = manager.assignShortcut(.translate, key: .q, modifiers: .option) else {
            return XCTFail("另一项快捷键不能改变截图键")
        }
        XCTAssertEqual(manager.shortcut(for: .screenshot)?.displayString, "⌥Q")
        XCTAssertEqual(manager.shortcut(for: .translate)?.displayString, "⌘2")
        preferences.set(Int(Key.w.carbonKeyCode), forKey: "shortcut_screenshot_keycode")
        preferences.set(Int(NSEvent.ModifierFlags.command.rawValue), forKey: "shortcut_screenshot_modifiers")
        let restarted = FakeSystem()
        let restored = makeManager(restarted)
        XCTAssertTrue(restored.conflictedActions.contains(.screenshot))
        XCTAssertFalse(restarted.made.contains { $0.key == .w && $0.modifiers == .command })
    }

    func testShortcutCaptureOnlyAcceptsRealModifiersAndInitialKeyDown() throws {
        func capture(_ flags: NSEvent.ModifierFlags, repeatKey: Bool = false) throws -> VoiceInputShortcut? {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: "œ", charactersIgnoringModifiers: "q",
                isARepeat: repeatKey, keyCode: UInt16(Key.q.carbonKeyCode)))
            return ShortcutRecordingSession.capture(event, allowFn: false)
        }
        XCTAssertEqual(try capture([.option, .capsLock]), .hotKey(.q, .option))
        XCTAssertNil(try capture(.capsLock))
        XCTAssertNil(try capture(.option, repeatKey: true))
    }

    func testScreenshotEscapeRoutesToVisibleOverlayWithoutStealingSaveSheet() {
        func target(_ event: Int?, _ key: Int?, _ visible: [Int], saving: Bool = false) -> Int? {
            ScreenshotOverlaySession.escapeTarget(eventView: event, keyView: key, visibleViews: visible, savePanelOpen: saving)
        }
        XCTAssertEqual(target(2, 1, [1, 2]), 2)
        XCTAssertEqual(target(nil, 2, [1, 2]), 2)
        XCTAssertEqual(target(1, nil, [2]), 2)
        XCTAssertEqual(target(nil, nil, [1]), 1)
        XCTAssertNil(target(nil, nil, []))
        XCTAssertNil(target(1, 1, [1], saving: true))
    }

    func testReassigningToAnOccupiedCombinationSwapsInsteadOfDuplicating() {
        let system = FakeSystem()
        let manager = makeManager(system)

        guard let translate = manager.shortcut(for: .translate),
              let chat = manager.shortcut(for: .chat) else {
            return XCTFail("缺少默认快捷键")
        }

        // 把两个动作设为最常用的组合，验证双向交换。
        manager.register(.translate, key: .two, modifiers: [.command])
        manager.register(.chat, key: .three, modifiers: [.command])
        defer {
            manager.register(.translate, key: translate.key, modifiers: translate.modifiers)
            manager.register(.chat, key: chat.key, modifiers: chat.modifiers)
        }

        let result = manager.assignShortcut(.translate, key: .three, modifiers: [.command])

        XCTAssertEqual(result, .swapped(.chat))
        XCTAssertEqual(manager.shortcut(for: .translate)?.displayString, "⌘3")
        XCTAssertEqual(manager.shortcut(for: .chat)?.displayString, "⌘2")
    }

    // MARK: - 普通快捷键与语音组合键共用不可用边界

    func testEveryActionRejectsReservedBareAndEscapeShortcuts() throws {
        saved(.screenshot, key: .c, modifiers: .option)
        saved(.speak, key: .l, modifiers: .option)
        let system = FakeSystem()
        let manager = makeManager(system)
        let invalid: [(key: Key, modifiers: NSEvent.ModifierFlags, hint: String)] = [
            (.w, .command, "⌘W"),
            (.q, .command, "⌘Q"),
            (.a, [], "修饰键"),
            (.escape, [], "Esc"),
            (.escape, .command, "Esc"),
        ]

        for action in HotKeyAction.allCases {
            let original = try XCTUnwrap(manager.shortcut(for: action))
            let madeBefore = system.made.count
            for candidate in invalid {
                guard case .rejected(let message) = manager.assignShortcut(
                    action, key: candidate.key, modifiers: candidate.modifiers
                ) else {
                    XCTFail("\(action.rawValue) 不应接受非法组合")
                    continue
                }
                XCTAssertTrue(message.contains(candidate.hint), "拒绝原因应说明具体限制：\(message)")
                XCTAssertEqual(manager.shortcut(for: action)?.displayString, original.displayString)
                XCTAssertEqual(system.made.count, madeBefore, "拒绝时不应创建或替换系统注册")
            }
        }
    }

    func testInvalidRegistrationCannotRetireTheWorkingShortcut() throws {
        let system = FakeSystem()
        let manager = makeManager(system)
        let original = try XCTUnwrap(manager.shortcut(for: .translate))
        let old = try XCTUnwrap(system.made.first {
            $0.key.carbonKeyCode == original.key.carbonKeyCode
                && $0.modifiers == original.modifiers
        })
        let madeBefore = system.made.count

        manager.register(.translate, key: .w, modifiers: .command)

        XCTAssertEqual(manager.shortcut(for: .translate)?.displayString, original.displayString)
        XCTAssertEqual(system.made.count, madeBefore)
        XCTAssertFalse(old.isPaused, "非法替换不应注销正在使用的旧快捷键")
    }

    func testLegacyInvalidActionShortcutsAreShownButNotRegisteredOrRewritten() {
        let defaults = preferences
        defaults.set(Int(Key.a.carbonKeyCode), forKey: "shortcut_translate_keycode")
        defaults.set(0, forKey: "shortcut_translate_modifiers")
        defaults.set(Int(Key.escape.carbonKeyCode), forKey: "shortcut_chat_keycode")
        defaults.set(NSEvent.ModifierFlags.option.rawValue, forKey: "shortcut_chat_modifiers")
        defaults.set(Int(Key.q.carbonKeyCode), forKey: "shortcut_screenshot_keycode")
        defaults.set(NSEvent.ModifierFlags.command.rawValue, forKey: "shortcut_screenshot_modifiers")
        defaults.set(Int(Key.w.carbonKeyCode), forKey: "shortcut_speak_keycode")
        defaults.set(NSEvent.ModifierFlags.command.rawValue, forKey: "shortcut_speak_modifiers")

        let system = FakeSystem()
        let manager = makeManager(system)

        XCTAssertTrue(manager.conflictedActions.contains(.translate))
        XCTAssertTrue(manager.conflictedActions.contains(.chat))
        XCTAssertTrue(manager.conflictedActions.contains(.screenshot))
        XCTAssertTrue(manager.conflictedActions.contains(.speak))
        manager.setEnabled(false, for: .translate)
        manager.setEnabled(true, for: .translate)
        XCTAssertTrue(manager.disabledActions.contains(.translate))
        XCTAssertTrue(manager.conflictedActions.contains(.translate))
        XCTAssertTrue(system.made.isEmpty, "旧持久化非法值不得注册进系统")
        XCTAssertTrue(manager.unavailableShortcutMessage(for: .translate)?.contains("修饰键") == true)
        XCTAssertTrue(manager.unavailableShortcutMessage(for: .chat)?.contains("Esc") == true)
        XCTAssertTrue(manager.unavailableShortcutMessage(for: .screenshot)?.contains("⌘W") == true)
        XCTAssertTrue(manager.unavailableShortcutMessage(for: .speak)?.contains("⌘Q") == true)
        XCTAssertEqual(defaults.integer(forKey: "shortcut_translate_keycode"), Int(Key.a.carbonKeyCode))
        XCTAssertEqual(defaults.integer(forKey: "shortcut_chat_modifiers"),
                       Int(NSEvent.ModifierFlags.option.rawValue))
        XCTAssertEqual(defaults.integer(forKey: "shortcut_screenshot_keycode"), Int(Key.q.carbonKeyCode))
        XCTAssertEqual(defaults.integer(forKey: "shortcut_speak_modifiers"),
                       Int(NSEvent.ModifierFlags.command.rawValue))
    }

    func testSwapDoesNotPropagateALegacyInvalidShortcutToAnotherAction() {
        let defaults = preferences
        defaults.set(Int(Key.w.carbonKeyCode), forKey: "shortcut_translate_keycode")
        defaults.set(NSEvent.ModifierFlags.command.rawValue, forKey: "shortcut_translate_modifiers")
        let system = FakeSystem()
        let manager = makeManager(system)
        let madeBefore = system.made.count

        guard case .rejected = manager.assignShortcut(.translate, key: .three, modifiers: .command) else {
            return XCTFail("当前快捷键不可用时不能交换，把旧值转给其它动作")
        }

        XCTAssertEqual(manager.shortcut(for: .translate)?.displayString, "⌘W")
        XCTAssertEqual(manager.shortcut(for: .chat)?.displayString, "⌘3")
        XCTAssertEqual(system.made.count, madeBefore)
    }

    func testVoiceFnAndDisabledBypassReservedShortcutRules() {
        XCTAssertNil(VoiceShortcutManager.validationMessage(for: .functionKey))
        XCTAssertNil(VoiceShortcutManager.validationMessage(for: .none))
        XCTAssertNil(VoiceShortcutManager.validationMessage(for: .hotKey(.w, [.command, .shift])))

        XCTAssertNotNil(VoiceShortcutManager.validationMessage(for: .hotKey(.w, [.command])))
        XCTAssertNotNil(VoiceShortcutManager.validationMessage(for: .hotKey(.q, [.command])))
        XCTAssertNotNil(VoiceShortcutManager.validationMessage(for: .hotKey(.a, [])))
        XCTAssertNotNil(VoiceShortcutManager.validationMessage(for: .hotKey(.escape, [.option])))
    }
}
