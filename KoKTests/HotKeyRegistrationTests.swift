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

    private func makeManager(_ system: FakeSystem) -> HotKeyManager {
        let manager = HotKeyManager(system: system)
        Self.retainedManagers.append(manager)
        return manager
    }

    // MARK: - 改完一个键，其它动作立即可用

    func testRecordingOneShortcutRestoresTheOthers() {
        let system = FakeSystem()
        let manager = makeManager(system)

        let expectedCount = HotKeyAction.allCases.count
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
        XCTAssertEqual(system.made.count, HotKeyAction.allCases.count, "取消不会新建热键——恢复的是原键")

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
        XCTAssertEqual(system.made.count, HotKeyAction.allCases.count, "放弃不会新建热键——恢复的是原键")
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

    func testPauseAndResumeCoverEveryAction() {
        let system = FakeSystem()
        let manager = makeManager(system)

        manager.pause()
        XCTAssertEqual(system.made.filter(\.isPaused).count, HotKeyAction.allCases.count)

        manager.resume()
        XCTAssertEqual(system.made.filter(\.isPaused).count, 0)
    }

    func testReassigningToAnOccupiedCombinationSwapsInsteadOfDuplicating() {
        let system = FakeSystem()
        let manager = makeManager(system)

        guard let translate = manager.shortcut(for: .translate),
              let chat = manager.shortcut(for: .chat) else {
            return XCTFail("缺少默认快捷键")
        }

        // 其它用例共享 UserDefaults：先给这两个动作一个确定的起点，结束后还原。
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
}
