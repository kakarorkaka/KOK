//
//  HotKeyConflictTests.swift
//  KoKTests
//
//  「按了完全没反应」这件事：注册动作本身不会报错，所以必须单独探测。
//
//  这组测试验证两件事：
//  1. 探测本身是真的能用的（注册一个组合 → 探测说不可用 → 注销 → 探测说可用）；
//  2. 管理器会把被占用的动作记下来，并给出一个现在就能用的替代组合。
//
//  测试不抢用户真实在用的 ⌘2 / ⌘3 / ⌥C / ⌥L：只用一个冷门组合做实验，
//  并且用完立刻注销。
//

import XCTest
import AppKit
import Carbon
import HotKey

@MainActor
final class HotKeyConflictTests: XCTestCase {

    /// 假的系统侧：只记账，不真的注册
    final class FakeHandle: HotKeyHandle {
        var keyDownHandler: (() -> Void)?
        var keyUpHandler: (() -> Void)?
        var isPaused = false
    }

    final class FakeSystem: HotKeySystem {
        /// 允许用的组合（"keyCode-modifiers"）；空集合 = 全部可用
        var usableCombos: Set<String> = []
        private(set) var made: [FakeHandle] = []

        func makeHotKey(key: Key, modifiers: NSEvent.ModifierFlags) -> HotKeyHandle {
            let handle = FakeHandle()
            made.append(handle)
            return handle
        }

        func isCombinationUsable(key: Key, modifiers: NSEvent.ModifierFlags) -> Bool {
            usableCombos.isEmpty || usableCombos.contains(Self.id(key: key, modifiers: modifiers))
        }

        static func id(key: Key, modifiers: NSEvent.ModifierFlags) -> String {
            "\(key.carbonKeyCode)-\(modifiers.intersection(.deviceIndependentFlagsMask).carbonFlags)"
        }
    }

    /// 管理器是 MainActor 隔离的类，同步测试方法结束时释放会撞上隔离析构；
    /// 让实例活到进程结束（同 HotKeyRegistrationTests）。
    private static var retainedManagers: [HotKeyManager] = []

    private let domain = "KoKTests-hotkey-conflict-\(UUID().uuidString)"
    private lazy var preferences = UserDefaults(suiteName: domain)!

    override func tearDown() async throws {
        preferences.removePersistentDomain(forName: domain)
        try await super.tearDown()
    }

    func testDeclinesOccupiedOptionalShortcutWithoutSavingIt() {
        let system = FakeSystem()
        system.usableCombos = [FakeSystem.id(key: .two, modifiers: .command),
                               FakeSystem.id(key: .three, modifiers: .command)]
        let manager = makeManager(system)
        guard case .rejected = manager.assignShortcut(.screenshot, key: .c, modifiers: .option)
        else { return XCTFail("不可抢用已有截图工具的按键") }
        XCTAssertEqual(system.made.count, 2)
        XCTAssertNil(manager.shortcut(for: .screenshot))
        XCTAssertNil(preferences.object(forKey: "shortcut_screenshot_keycode"))
    }

    private func makeManager(_ system: FakeSystem) -> HotKeyManager {
        let manager = HotKeyManager(system: system, defaults: preferences)
        Self.retainedManagers.append(manager)
        return manager
    }

    // MARK: - 探测本身是真的能用的

    func testProbeReportsOccupiedCombination() throws {
        // 找一个当前确实空闲的冷门组合，实验做完再还回去
        let candidates: [(Key, NSEvent.ModifierFlags)] = [
            (.j, [.control, .option, .shift, .command]),
            (.k, [.control, .option, .shift, .command]),
            (.j, [.control, .option, .shift]),
            (.k, [.control, .option, .shift])
        ]
        guard let (key, modifiers) = candidates.first(where: {
            HotKeyConflict.isAvailable(key: $0.0, modifiers: $0.1)
        }) else {
            throw XCTSkip("这台机器上四个候选组合都被占用了，跳过探测实验")
        }

        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            key.carbonKeyCode,
            modifiers.carbonFlags,
            EventHotKeyID(signature: 0x4B4F4B70, id: 99),
            GetEventDispatcherTarget(),
            0,
            &ref
        )
        XCTAssertEqual(status, noErr, "实验前提：先由测试自己占住这个组合")
        let occupied = try XCTUnwrap(ref)
        defer { UnregisterEventHotKey(occupied) }

        XCTAssertFalse(
            HotKeyConflict.isAvailable(key: key, modifiers: modifiers),
            "被占用的组合必须探测为不可用"
        )

        UnregisterEventHotKey(occupied)
        XCTAssertTrue(
            HotKeyConflict.isAvailable(key: key, modifiers: modifiers),
            "注销之后必须重新探测为可用"
        )
    }

    func testProbeRejectsModifierOnlyCombination() {
        XCTAssertFalse(
            HotKeyConflict.isAvailable(key: .a, modifiers: []),
            "没有修饰键的组合不算全局热键"
        )
    }

    // MARK: - 管理器记住冲突，并给出替代

    func testManagerRecordsConflictedActionsAndSuggestsAlternative() {
        let system = FakeSystem()
        // 只有替代组合可用：⌘2 / ⌘3 都被占
        let translateAlternative = HotKeyAction.translate.alternativeShortcuts[0]
        system.usableCombos = [FakeSystem.id(key: translateAlternative.key, modifiers: translateAlternative.modifiers)]

        let manager = makeManager(system)
        // 其它用例可能改过测试域里的默认键；先把起点固定下来
        manager.register(.translate, key: .two, modifiers: [.command])
        manager.register(.chat, key: .three, modifiers: [.command])

        XCTAssertTrue(manager.conflictedActions.contains(.translate))
        XCTAssertTrue(manager.conflictedActions.contains(.chat), "⌘3 也被占，同样应该记下来")

        let alternative = manager.suggestedAlternative(for: .translate)
        XCTAssertEqual(alternative?.key.carbonKeyCode, translateAlternative.key.carbonKeyCode)
        XCTAssertEqual(
            alternative?.modifiers.intersection(.deviceIndependentFlagsMask).carbonFlags,
            translateAlternative.modifiers.carbonFlags
        )

        XCTAssertTrue(manager.applySuggestedAlternative(for: .translate))
        XCTAssertFalse(manager.conflictedActions.contains(.translate), "换完之后就不该再算冲突")
        XCTAssertEqual(manager.shortcut(for: .translate)?.displayString, "⌃1")
    }

    func testManagerReportsNoConflictWhenEverythingIsFree() {
        let system = FakeSystem()
        let manager = makeManager(system)
        manager.register(.translate, key: .two, modifiers: [.command])
        manager.register(.chat, key: .three, modifiers: [.command])

        XCTAssertTrue(manager.conflictedActions.isEmpty)
        XCTAssertNotNil(manager.suggestedAlternative(for: .translate), "没有冲突时界面上不会去问，但问到就该有答案")
    }

    func testSuggestedAlternativeSkipsCombinationsTakenByKoKItself() {
        let system = FakeSystem()
        let manager = makeManager(system)
        // 让「提问」先占住 ⌃1（翻译的第一个候选），再看翻译还能拿到什么
        manager.register(.chat, key: .one, modifiers: [.control])
        manager.register(.translate, key: .two, modifiers: [.command])

        let alternative = manager.suggestedAlternative(for: .translate)
        XCTAssertNotNil(alternative)
        XCTAssertFalse(
            alternative?.isSame(as: HotKeyManager.Shortcut(key: .one, modifiers: [.control])) == true,
            "替代组合不能和 KoK 自己的其它动作撞"
        )
    }
}
