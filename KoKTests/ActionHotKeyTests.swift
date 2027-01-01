//
//  ActionHotKeyTests.swift
//  KoKTests
//
//  自定义动作快捷键的隔离场景测试：系统注册只写入内存 fake，
//  资料只写入独立 UserDefaults suite。不访问 .shared、真实用户资料或真实全局热键。
//

import XCTest
import Foundation
import AppKit
import HotKey

@MainActor
final class ActionHotKeyTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "KoKTests-action-hotkeys-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    func testContextTapAndHoldHaveSeparateReleasePaths() async throws {
        let store = try makeEmptyStore()
        let system = FakeSystem()
        let palette = shortcut(.k)
        try store.setPaletteShortcut(palette)
        var reply = GuidedAction.reply.template
        reply.shortcut = shortcut(.r)
        try store.save(reply)
        let keys = ActionHotKeys(store: store, system: system) { [] }
        var events = [String]()
        keys.beginContextHold = { events.append($0 == nil ? "hold-menu" : "hold-reply") }
        keys.endContextHold = { events.append($0 ? "cancel" : "finish") }
        keys.start { events.append($0 == nil ? "tap-menu" : "tap-reply") }
        let menu = try liveHandle(for: palette, in: system)
        let action = try liveHandle(for: XCTUnwrap(reply.shortcut), in: system)
        menu.pressDown()
        menu.pressDown()
        menu.keyUpHandler?()
        action.pressDown()
        action.keyUpHandler?()
        XCTAssertEqual(events, ["tap-menu", "tap-reply"])

        keys.holdThreshold = .zero
        action.pressDown()
        for _ in 0..<100 where events.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        menu.keyUpHandler?()
        action.keyUpHandler?()
        action.keyUpHandler?()
        XCTAssertEqual(events, ["tap-menu", "tap-reply", "hold-reply", "finish"])
        menu.pressDown()
        for _ in 0..<100 where events.count < 5 { try await Task.sleep(for: .milliseconds(5)) }
        keys.setPaused(true)
        menu.keyUpHandler?()
        XCTAssertEqual(Array(events.suffix(2)), ["hold-menu", "cancel"])
    }

    func testRebindingAndLocalToolsNeverStartPendingDictation() async throws {
        let store = try makeEmptyStore()
        let system = FakeSystem()
        var action = GuidedAction.think.template
        action.shortcut = shortcut(.r)
        try store.save(action)
        var local = KoKAction.local(.readText)
        local.shortcut = shortcut(.k)
        try store.save(local)
        let keys = ActionHotKeys(store: store, system: system) { [] }
        var taps = [UUID?]()
        keys.beginContextHold = { _ in XCTFail("不应开始听写") }
        keys.start { taps.append($0) }
        let old = try liveHandle(for: XCTUnwrap(action.shortcut), in: system)
        old.pressDown()
        action.name = "已修改"
        try store.save(action)
        old.keyUpHandler?()
        XCTAssertTrue(taps.isEmpty)
        let ocr = try liveHandle(for: XCTUnwrap(local.shortcut), in: system)
        ocr.pressDown()
        XCTAssertEqual(taps, [local.id])
        ocr.keyUpHandler?()
        XCTAssertEqual(taps, [local.id])
    }

    // MARK: - 内存假的系统实现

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

        /// 与真实 HotKeysController 一致：暂停的 handle 不会收到按键。
        func pressDown() {
            guard !isPaused else { return }
            keyDownHandler?()
        }
    }

    final class FakeSystem: HotKeySystem {
        struct Combo: Hashable {
            let code: UInt32
            let flags: UInt

            init(key: Key, modifiers: NSEvent.ModifierFlags) {
                code = key.carbonKeyCode
                flags = modifiers.intersection(
                    [.command, .option, .control, .shift]
                ).rawValue
            }

            init(shortcut: ActionShortcut) {
                code = shortcut.code
                flags = shortcut.flags
            }
        }

        private(set) var made: [FakeHotKey] = []
        private(set) var probes: [Combo] = []
        var unavailable: Set<Combo> = []

        /// 模拟生产环境的探测：已注册的组合再次试探会返回占用。
        /// 用来确认刷新时不会把仍在册的旧绑定误判成冲突。
        var treatsRegisteredAsUnavailable = false

        func makeHotKey(key: Key, modifiers: NSEvent.ModifierFlags) -> HotKeyHandle {
            let handle = FakeHotKey(key: key, modifiers: modifiers)
            made.append(handle)
            return handle
        }

        func isCombinationUsable(key: Key, modifiers: NSEvent.ModifierFlags) -> Bool {
            let combo = Combo(key: key, modifiers: modifiers)
            probes.append(combo)
            if unavailable.contains(combo) { return false }
            if treatsRegisteredAsUnavailable,
               made.contains(where: {
                   !$0.isPaused
                       && Combo(key: $0.key, modifiers: $0.modifiers) == combo
               }) {
                return false
            }
            return true
        }
    }

    // MARK: - 场景辅助

    private func shortcut(
        _ key: Key,
        _ modifiers: NSEvent.ModifierFlags = [.command, .option]
    ) -> ActionShortcut {
        ActionShortcut(key: key, modifiers: modifiers)
    }

    private func makeEmptyStore() throws -> ActionStore {
        let store = ActionStore(defaults: defaults)
        for action in store.actions {
            try store.remove(id: action.id)
        }
        XCTAssertTrue(store.actions.isEmpty)
        XCTAssertNil(store.loadIssue)
        return store
    }

    /// 发布在赋值前通知，refresh 由一个 @MainActor Task 延后合并；
    /// 让出主线程执行器即可稳定地等到最终状态，不做时间等待。
    private func settle() async {
        for _ in 0..<8 {
            await Task.yield()
        }
    }

    private func liveHandles(in system: FakeSystem) -> [FakeHotKey] {
        system.made.filter { !$0.isPaused }
    }

    private func liveHandle(
        for shortcut: ActionShortcut,
        in system: FakeSystem
    ) throws -> FakeHotKey {
        let expected = FakeSystem.Combo(shortcut: shortcut)
        let matches = system.made.filter {
            !$0.isPaused
                && FakeSystem.Combo(key: $0.key, modifiers: $0.modifiers) == expected
        }
        XCTAssertEqual(matches.count, 1, "同一个组合应只有一个在册 handle")
        return try XCTUnwrap(matches.last)
    }

    private func assertCheckFails(
        _ expression: @autoclosure () throws -> Void,
        contains expected: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try expression(), file: file, line: line) { error in
            XCTAssertTrue(
                error is ActionProblem,
                "check 应抛出 ActionProblem，实际为 \(error)",
                file: file,
                line: line
            )
            XCTAssertTrue(
                error.localizedDescription.contains(expected),
                "错误信息「\(error.localizedDescription)」应包含「\(expected)」",
                file: file,
                line: line
            )
        }
    }

    // MARK: - 菜单与单键注册

    func testMenuAndActionShortcutsRegisterAndDispatchByBindingIdentifier() async throws {
        let store = try makeEmptyStore()
        let first = KoKAction(
            name: "译成英文",
            instruction: "把输入译成英文。",
            shortcut: shortcut(.a)
        )
        let second = KoKAction(
            name: "整理要点",
            instruction: "列出输入中的要点。",
            shortcut: shortcut(.b)
        )
        let noShortcut = KoKAction(
            name: "没有快捷键",
            instruction: "保持未绑定。"
        )
        let disabled = KoKAction(
            name: "停用绑定",
            instruction: "停用动作不注册。",
            shortcut: shortcut(.d),
            isEnabled: false
        )
        try store.save(first)
        try store.save(second)
        try store.save(noShortcut)
        try store.save(disabled)
        let menu = shortcut(.m, [.command, .shift])
        try store.setPaletteShortcut(menu)

        let system = FakeSystem()
        let hotKeys = ActionHotKeys(store: store, system: system, existing: { [] })
        var fired: [UUID?] = []
        hotKeys.start { fired.append($0) }

        XCTAssertTrue(hotKeys.issues.isEmpty)
        XCTAssertNil(hotKeys.paletteIssue)
        XCTAssertEqual(system.made.count, 3)
        XCTAssertEqual(
            Set(liveHandles(in: system).map {
                FakeSystem.Combo(key: $0.key, modifiers: $0.modifiers)
            }),
            Set([
                FakeSystem.Combo(shortcut: shortcut(.a)),
                FakeSystem.Combo(shortcut: shortcut(.b)),
                FakeSystem.Combo(shortcut: menu)
            ])
        )
        let disabledCombo = FakeSystem.Combo(shortcut: shortcut(.d))
        XCTAssertFalse(system.made.contains {
            FakeSystem.Combo(key: $0.key, modifiers: $0.modifiers) == disabledCombo
        }, "禁用动作和未设置快捷键的动作都不应注册")

        try liveHandle(for: first.shortcut!, in: system).pressDown()
        try liveHandle(for: menu, in: system).pressDown()
        try liveHandle(for: second.shortcut!, in: system).pressDown()

        XCTAssertEqual(fired.count, 3)
        XCTAssertEqual(Set(fired.compactMap { $0 }), Set([first.id, second.id]))
        XCTAssertEqual(fired.filter { $0 == nil }.count, 1, "菜单回调的标识应为 nil")
    }

    // MARK: - 双向冲突与归属

    func testCheckAndOwnerCoverBuiltInMenuAndActionConflicts() async throws {
        let store = try makeEmptyStore()
        let first = KoKAction(
            name: "译成英文",
            instruction: "把输入译成英文。",
            shortcut: shortcut(.a)
        )
        let second = KoKAction(
            name: "整理要点",
            instruction: "列出输入中的要点。",
            shortcut: shortcut(.b)
        )
        try store.save(first)
        try store.save(second)
        let menu = shortcut(.m, [.command, .shift])
        try store.setPaletteShortcut(menu)

        let builtIn = HotKeyManager.Shortcut(key: .t, modifiers: [.option])
        let builtInActionShortcut = shortcut(.t, [.option])
        let hotKeys = ActionHotKeys(
            store: store,
            system: FakeSystem(),
            existing: { [(builtIn, "翻译")] }
        )
        let firstCombo = try XCTUnwrap(first.shortcut?.shortcut)
        let secondCombo = try XCTUnwrap(second.shortcut?.shortcut)
        let menuCombo = try XCTUnwrap(menu.shortcut)

        XCTAssertEqual(hotKeys.owner(of: menuCombo), "动作菜单")
        XCTAssertEqual(hotKeys.owner(of: firstCombo), first.name)
        XCTAssertEqual(hotKeys.owner(of: secondCombo), second.name)
        XCTAssertNil(hotKeys.owner(of: HotKeyManager.Shortcut(key: .z, modifiers: [.control])))

        // 内置/语音快捷键的 existing 始终阻塞动作与菜单。
        assertCheckFails(
            try hotKeys.check(builtInActionShortcut, excluding: first.id),
            contains: "翻译"
        )
        assertCheckFails(
            try hotKeys.check(builtInActionShortcut, excluding: nil),
            contains: "翻译"
        )

        // 动作不能占用菜单键，菜单也不能占用启用动作的键。
        assertCheckFails(
            try hotKeys.check(menu, excluding: first.id),
            contains: "动作菜单"
        )
        assertCheckFails(
            try hotKeys.check(first.shortcut!, excluding: nil),
            contains: first.name
        )
        assertCheckFails(
            try hotKeys.check(second.shortcut!, excluding: nil),
            contains: second.name
        )

        // 两个动作互相占用，两个方向都应指出对方。
        assertCheckFails(
            try hotKeys.check(first.shortcut!, excluding: second.id),
            contains: first.name
        )
        assertCheckFails(
            try hotKeys.check(second.shortcut!, excluding: first.id),
            contains: second.name
        )

        // 自己当前使用的绑定、菜单自己的绑定，以及没有快捷键都应通过。
        XCTAssertNoThrow(try hotKeys.check(first.shortcut!, excluding: first.id))
        XCTAssertNoThrow(try hotKeys.check(second.shortcut!, excluding: second.id))
        XCTAssertNoThrow(try hotKeys.check(menu, excluding: nil))
        XCTAssertNoThrow(try hotKeys.check(nil, excluding: first.id))
    }

    // MARK: - 改名、禁用、删除与旧回调

    func testRenameKeepsRegistrationAndUpdatesOwnerAndCallbackIdentity() async throws {
        let store = try makeEmptyStore()
        var action = KoKAction(
            name: "旧名称",
            instruction: "保持原动作标识。",
            shortcut: shortcut(.a)
        )
        try store.save(action)
        let key = try XCTUnwrap(action.shortcut)
        let system = FakeSystem()
        let hotKeys = ActionHotKeys(store: store, system: system, existing: { [] })
        var fired: [UUID?] = []
        hotKeys.start { fired.append($0) }

        let handle = try liveHandle(for: key, in: system)
        let callback = try XCTUnwrap(handle.keyDownHandler)
        let madeBefore = system.made.count

        action.name = "新名称"
        try store.save(action)
        await settle()

        XCTAssertEqual(system.made.count, madeBefore, "只改名不应重建系统热键")
        XCTAssertFalse(handle.isPaused)
        let activeHandle = try liveHandle(for: key, in: system)
        XCTAssertTrue(handle === activeHandle)
        XCTAssertEqual(hotKeys.owner(of: try XCTUnwrap(key.shortcut)), "新名称")
        XCTAssertTrue(hotKeys.issues.isEmpty)

        callback()
        handle.pressDown()
        XCTAssertEqual(fired.compactMap { $0 }, [action.id, action.id])
    }

    func testChangingShortcutRetiresOldCallbackAndClearingRemovesBinding() async throws {
        let store = try makeEmptyStore()
        var action = KoKAction(
            name: "切换快捷键",
            instruction: "只保留新绑定。",
            shortcut: shortcut(.a)
        )
        try store.save(action)
        let original = try XCTUnwrap(action.shortcut)
        let replacement = shortcut(.b)
        let system = FakeSystem()
        let hotKeys = ActionHotKeys(store: store, system: system, existing: { [] })
        var fired: [UUID?] = []
        hotKeys.start { fired.append($0) }

        let originalHandle = try liveHandle(for: original, in: system)
        let originalCallback = try XCTUnwrap(originalHandle.keyDownHandler)

        action.shortcut = replacement
        try store.save(action)
        await settle()

        let replacementHandle = try liveHandle(for: replacement, in: system)
        let replacementCallback = try XCTUnwrap(replacementHandle.keyDownHandler)
        XCTAssertTrue(originalHandle.isPaused)
        XCTAssertNil(originalHandle.keyDownHandler)
        XCTAssertEqual(system.made.count, 2, "改键只应创建一个替代 handle")
        XCTAssertNil(hotKeys.owner(of: try XCTUnwrap(original.shortcut)))
        XCTAssertEqual(
            hotKeys.owner(of: try XCTUnwrap(replacement.shortcut)),
            action.name
        )

        originalCallback()
        originalHandle.pressDown()
        replacementHandle.pressDown()
        XCTAssertEqual(fired.compactMap { $0 }, [action.id])

        action.shortcut = nil
        try store.save(action)
        await settle()

        XCTAssertTrue(replacementHandle.isPaused)
        XCTAssertNil(replacementHandle.keyDownHandler)
        XCTAssertTrue(liveHandles(in: system).isEmpty)
        XCTAssertNil(hotKeys.owner(of: try XCTUnwrap(replacement.shortcut)))
        XCTAssertEqual(system.made.count, 2, "清除快捷键不应新建 handle")

        originalCallback()
        replacementCallback()
        replacementHandle.pressDown()
        XCTAssertEqual(fired.compactMap { $0 }, [action.id], "旧回调在改键或清除后都不能再触发")
        XCTAssertTrue(hotKeys.issues.isEmpty)
    }

    func testDisableAndReenableRetireOldHandleAndCallbacks() async throws {
        let store = try makeEmptyStore()
        var action = KoKAction(
            name: "可停用动作",
            instruction: "停用时交出快捷键。",
            shortcut: shortcut(.a)
        )
        try store.save(action)
        let key = try XCTUnwrap(action.shortcut)
        let system = FakeSystem()
        let hotKeys = ActionHotKeys(store: store, system: system, existing: { [] })
        var fired: [UUID?] = []
        hotKeys.start { fired.append($0) }
        let combo = try XCTUnwrap(key.shortcut)

        let firstHandle = try liveHandle(for: key, in: system)
        let firstCallback = try XCTUnwrap(firstHandle.keyDownHandler)

        action.isEnabled = false
        try store.save(action)
        await settle()

        XCTAssertTrue(firstHandle.isPaused)
        XCTAssertNil(firstHandle.keyDownHandler)
        XCTAssertTrue(liveHandles(in: system).isEmpty)
        XCTAssertNil(hotKeys.owner(of: combo))
        XCTAssertEqual(system.made.count, 1)

        firstCallback()
        firstHandle.pressDown()
        XCTAssertTrue(fired.isEmpty, "禁用后旧回调不能再触发")

        action.isEnabled = true
        try store.save(action)
        await settle()

        XCTAssertEqual(system.made.count, 2)
        let secondHandle = try liveHandle(for: key, in: system)
        XCTAssertFalse(firstHandle === secondHandle)
        XCTAssertEqual(hotKeys.owner(of: combo), action.name)
        XCTAssertTrue(hotKeys.issues.isEmpty)

        firstCallback()
        firstHandle.pressDown()
        secondHandle.pressDown()
        XCTAssertEqual(fired.compactMap { $0 }, [action.id], "重新启用后只有新 handle 的旧键位有效")
    }

    func testDeleteRetiresBindingAndStaleCallbackCannotFireAReusedShortcut() async throws {
        let store = try makeEmptyStore()
        let original = KoKAction(
            name: "原动作",
            instruction: "将被删除。",
            shortcut: shortcut(.a)
        )
        try store.save(original)
        let key = try XCTUnwrap(original.shortcut)
        let system = FakeSystem()
        let hotKeys = ActionHotKeys(store: store, system: system, existing: { [] })
        var fired: [UUID?] = []
        hotKeys.start { fired.append($0) }
        let combo = try XCTUnwrap(key.shortcut)

        let oldHandle = try liveHandle(for: key, in: system)
        let oldCallback = try XCTUnwrap(oldHandle.keyDownHandler)

        try store.remove(id: original.id)
        await settle()

        XCTAssertTrue(oldHandle.isPaused)
        XCTAssertNil(oldHandle.keyDownHandler)
        XCTAssertTrue(liveHandles(in: system).isEmpty)
        XCTAssertNil(hotKeys.owner(of: combo))
        XCTAssertEqual(system.made.count, 1)

        oldCallback()
        oldHandle.pressDown()
        XCTAssertTrue(fired.isEmpty)

        let replacement = KoKAction(
            name: "接管快捷键",
            instruction: "复用同一个组合。",
            shortcut: key
        )
        try store.save(replacement)
        await settle()

        XCTAssertEqual(system.made.count, 2)
        let newHandle = try liveHandle(for: key, in: system)
        XCTAssertFalse(oldHandle === newHandle)
        XCTAssertEqual(hotKeys.owner(of: combo), replacement.name)
        XCTAssertTrue(hotKeys.issues.isEmpty)

        oldCallback()
        oldHandle.pressDown()
        newHandle.pressDown()
        XCTAssertEqual(fired.compactMap { $0 }, [replacement.id])
    }

    // MARK: - 暂停、恢复与变更合并

    func testPauseAndResumeGateCallbacksWithoutRecreatingHandles() async throws {
        let store = try makeEmptyStore()
        let action = KoKAction(
            name: "暂停验证",
            instruction: "暂停期间不响应。",
            shortcut: shortcut(.a)
        )
        try store.save(action)
        let menu = shortcut(.m, [.command, .shift])
        try store.setPaletteShortcut(menu)
        let system = FakeSystem()
        let hotKeys = ActionHotKeys(store: store, system: system, existing: { [] })
        var fired: [UUID?] = []
        hotKeys.start { fired.append($0) }

        let actionHandle = try liveHandle(for: action.shortcut!, in: system)
        let menuHandle = try liveHandle(for: menu, in: system)
        let callback = try XCTUnwrap(actionHandle.keyDownHandler)
        let madeBefore = system.made.count

        hotKeys.setPaused(true)
        XCTAssertTrue(liveHandles(in: system).isEmpty)
        actionHandle.pressDown()
        menuHandle.pressDown()
        callback()
        XCTAssertTrue(fired.isEmpty, "暂停时按键与已保存回调都应被压住")

        hotKeys.setPaused(true)
        XCTAssertEqual(system.made.count, madeBefore)
        hotKeys.setPaused(false)

        XCTAssertEqual(system.made.count, madeBefore, "没有变更时恢复应复用原 handle")
        XCTAssertEqual(liveHandles(in: system).count, 2)

        actionHandle.pressDown()
        menuHandle.pressDown()
        callback()
        XCTAssertEqual(fired.compactMap { $0 }, [action.id, action.id])
        XCTAssertEqual(fired.filter { $0 == nil }.count, 1)
    }

    func testStoreChangesWhilePausedReconcileAndRetireOldCallbacksOnResume() async throws {
        let store = try makeEmptyStore()
        var action = KoKAction(
            name: "暂停中改键",
            instruction: "恢复后只保留新键。",
            shortcut: shortcut(.a)
        )
        try store.save(action)
        let firstMenu = shortcut(.m, [.command, .shift])
        try store.setPaletteShortcut(firstMenu)
        let system = FakeSystem()
        let hotKeys = ActionHotKeys(store: store, system: system, existing: { [] })
        var fired: [UUID?] = []
        hotKeys.start { fired.append($0) }

        let oldActionHandle = try liveHandle(for: action.shortcut!, in: system)
        let oldMenuHandle = try liveHandle(for: firstMenu, in: system)
        let oldCallback = try XCTUnwrap(oldActionHandle.keyDownHandler)

        hotKeys.setPaused(true)
        let secondKey = shortcut(.b)
        action.shortcut = secondKey
        try store.save(action)
        let added = KoKAction(
            name: "暂停中新增",
            instruction: "恢复时再注册。",
            shortcut: shortcut(.c)
        )
        try store.save(added)
        let secondMenu = shortcut(.p, [.command, .shift])
        try store.setPaletteShortcut(secondMenu)
        await settle()

        XCTAssertEqual(system.made.count, 2, "暂停期间只能标记脏状态，不能注册新键")
        XCTAssertTrue(liveHandles(in: system).isEmpty)
        oldActionHandle.pressDown()
        oldMenuHandle.pressDown()
        oldCallback()
        XCTAssertTrue(fired.isEmpty)

        hotKeys.setPaused(false)

        XCTAssertEqual(system.made.count, 5, "恢复时应为两处改动和新增动作各建一个新 handle")
        XCTAssertEqual(liveHandles(in: system).count, 3)
        XCTAssertTrue(oldActionHandle.isPaused)
        XCTAssertTrue(oldMenuHandle.isPaused)
        let newActionHandle = try liveHandle(for: secondKey, in: system)
        let addedKey = try XCTUnwrap(added.shortcut)
        let addedHandle = try liveHandle(for: addedKey, in: system)
        let newMenuHandle = try liveHandle(for: secondMenu, in: system)

        oldCallback()
        oldActionHandle.pressDown()
        oldMenuHandle.pressDown()
        newActionHandle.pressDown()
        addedHandle.pressDown()
        newMenuHandle.pressDown()
        XCTAssertEqual(fired.compactMap { $0 }, [action.id, added.id])
        XCTAssertEqual(fired.filter { $0 == nil }.count, 1)
        XCTAssertTrue(hotKeys.issues.isEmpty)
        XCTAssertNil(hotKeys.paletteIssue)
    }

    // MARK: - 不可用组合与保留键

    func testUnavailableCombinationsReportPerBindingIssuesAndRecoverOnChange() async throws {
        let store = try makeEmptyStore()
        var blockedAction = KoKAction(
            name: "被系统占用",
            instruction: "需要换键。",
            shortcut: shortcut(.u)
        )
        let workingAction = KoKAction(
            name: "仍然可用",
            instruction: "保持正常注册。",
            shortcut: shortcut(.j)
        )
        try store.save(blockedAction)
        try store.save(workingAction)
        let blockedMenu = shortcut(.k, [.command, .shift])
        try store.setPaletteShortcut(blockedMenu)
        let blockedKey = try XCTUnwrap(blockedAction.shortcut)
        let workingKey = try XCTUnwrap(workingAction.shortcut)

        let system = FakeSystem()
        system.unavailable = [
            FakeSystem.Combo(shortcut: blockedKey),
            FakeSystem.Combo(shortcut: blockedMenu)
        ]
        let hotKeys = ActionHotKeys(store: store, system: system, existing: { [] })
        var fired: [UUID?] = []

        assertCheckFails(
            try hotKeys.check(blockedKey, excluding: blockedAction.id),
            contains: "不可用"
        )
        assertCheckFails(
            try hotKeys.check(blockedMenu, excluding: nil),
            contains: "不可用"
        )
        XCTAssertTrue(system.made.isEmpty, "检查失败不能创建系统 handle")

        hotKeys.start { fired.append($0) }

        XCTAssertEqual(system.made.count, 1, "只有可用动作能注册")
        XCTAssertTrue(liveHandles(in: system).allSatisfy {
            FakeSystem.Combo(key: $0.key, modifiers: $0.modifiers)
                == FakeSystem.Combo(shortcut: workingKey)
        })
        let blockedIssue = try XCTUnwrap(hotKeys.issues[blockedAction.id])
        XCTAssertTrue(blockedIssue.contains("不可用"))
        XCTAssertNil(hotKeys.issues[workingAction.id])
        let menuIssue = try XCTUnwrap(hotKeys.paletteIssue)
        XCTAssertTrue(menuIssue.contains("不可用"))
        let blockedCombos = Set([
            FakeSystem.Combo(shortcut: blockedKey),
            FakeSystem.Combo(shortcut: blockedMenu)
        ])
        XCTAssertFalse(system.made.contains {
            blockedCombos.contains(FakeSystem.Combo(key: $0.key, modifiers: $0.modifiers))
        })

        try liveHandle(for: workingKey, in: system).pressDown()
        XCTAssertEqual(fired.compactMap { $0 }, [workingAction.id])

        // 用户改到可用组合后，绑定和问题列表都应恢复。
        system.unavailable.removeAll()
        let recoveredKey = shortcut(.r)
        blockedAction.shortcut = recoveredKey
        try store.save(blockedAction)
        let recoveredMenu = shortcut(.n, [.command, .shift])
        try store.setPaletteShortcut(recoveredMenu)
        await settle()

        XCTAssertTrue(hotKeys.issues.isEmpty)
        XCTAssertNil(hotKeys.paletteIssue)
        XCTAssertEqual(liveHandles(in: system).count, 3)
        let recoveredHandle = try liveHandle(for: recoveredKey, in: system)
        let recoveredMenuHandle = try liveHandle(for: recoveredMenu, in: system)
        XCTAssertFalse(system.made.contains {
            blockedCombos.contains(FakeSystem.Combo(key: $0.key, modifiers: $0.modifiers))
        }, "旧的不可用组合从未注册，修复后也不应补注册")

        recoveredHandle.pressDown()
        recoveredMenuHandle.pressDown()
        XCTAssertEqual(fired.compactMap { $0 }, [workingAction.id, blockedAction.id])
        XCTAssertEqual(fired.filter { $0 == nil }.count, 1)
    }

    func testReservedUnsafeAndShiftOnlyCombinationsAreRejectedEverywhere() async throws {
        let store = try makeEmptyStore()
        let system = FakeSystem()
        let hotKeys = ActionHotKeys(store: store, system: system, existing: { [] })

        let invalid: [(label: String, shortcut: ActionShortcut, message: String)] = [
            ("无修饰键", shortcut(.a, []), "修饰键"),
            ("仅 Shift", shortcut(.a, [.shift]), "请搭配"),
            ("Esc", shortcut(.escape, [.command]), "Esc 用于取消"),
            ("⌥Esc", shortcut(.escape, [.option]), "Esc 用于取消"),
            ("⌘W", shortcut(.w, [.command]), "关闭和退出"),
            ("⌘Q", shortcut(.q, [.command]), "关闭和退出")
        ]
        for (index, item) in invalid.enumerated() {
            let issue = try XCTUnwrap(item.shortcut.validationError, item.label)
            XCTAssertTrue(issue.contains(item.message), "\(item.label)：\(issue)")
            assertCheckFails(
                try hotKeys.check(item.shortcut, excluding: UUID()),
                contains: item.message
            )
            XCTAssertThrowsError(try store.save(KoKAction(
                name: "拒绝键 \(index)",
                instruction: "不可保存。",
                shortcut: item.shortcut
            )))
        }

        let commandOnlyKeys: [Key] = [
            .c, .v, .x, .a, .z, .s, .f, .tab, .space, .return, .comma
        ]
        for (index, key) in commandOnlyKeys.enumerated() {
            let candidate = shortcut(key, [.command])
            XCTAssertEqual(
                candidate.validationError,
                "这是常用的系统操作，请换一个组合",
                "\(key)"
            )
            assertCheckFails(
                try hotKeys.check(candidate, excluding: nil),
                contains: "常用的系统操作"
            )
            XCTAssertThrowsError(try store.save(KoKAction(
                name: "常用操作 \(index)",
                instruction: "不可保存。",
                shortcut: candidate
            )))
        }
        XCTAssertTrue(store.actions.isEmpty)
        XCTAssertTrue(system.made.isEmpty)

        // 只有「恰好单修饰键」被拦；带上述键的其它组合仍可用。
        let allowed = [
            shortcut(.w, [.command, .shift]),
            shortcut(.q, [.command, .option]),
            shortcut(.c, [.command, .option]),
            shortcut(.a, [.shift, .option])
        ]
        for candidate in allowed {
            XCTAssertNil(candidate.validationError, candidate.displayString)
        }

        // 初始化只保留协议支持的物理修饰键，不把大小写/数字键盘状态当成身份。
        let normalized = shortcut(.k, [.command, .capsLock, .numericPad, .function])
        XCTAssertNil(normalized.validationError)
        XCTAssertEqual(normalized.flags, shortcut(.k, [.command]).flags)
    }

    func testMalformedDecodedShortcutFlagsAndUnknownKeyAreRejected() async throws {
        func decoded(code: UInt32, flags: UInt) throws -> ActionShortcut {
            let json = "{\"code\":\(code),\"flags\":\(flags)}"
            return try JSONDecoder().decode(ActionShortcut.self, from: Data(json.utf8))
        }

        let valid = shortcut(.k, [.command])
        let extraFlags = valid.flags | NSEvent.ModifierFlags.capsLock.rawValue
        let withExtraFlags = try decoded(code: valid.code, flags: extraFlags)
        XCTAssertEqual(withExtraFlags.validationError, "无法识别这个组合，请重新录制")

        let unknownKey = try decoded(code: 0xFFFF, flags: valid.flags)
        XCTAssertNil(unknownKey.shortcut)
        XCTAssertEqual(unknownKey.displayString, "无效快捷键")
        XCTAssertEqual(unknownKey.validationError, "无法识别这个组合，请重新录制")

        let store = try makeEmptyStore()
        let hotKeys = ActionHotKeys(store: store, system: FakeSystem(), existing: { [] })
        assertCheckFails(
            try hotKeys.check(withExtraFlags, excluding: nil),
            contains: "无法识别"
        )
        assertCheckFails(
            try hotKeys.check(unknownKey, excluding: nil),
            contains: "无法识别"
        )
        XCTAssertThrowsError(try store.save(KoKAction(
            name: "畸形快捷键",
            instruction: "不可保存。",
            shortcut: withExtraFlags
        )))
        XCTAssertTrue(store.actions.isEmpty)
    }

    func testExistingBindingsAreNotProbedAsConflictsWhenOtherActionsChange() async throws {
        let store = try makeEmptyStore()
        let first = KoKAction(
            name: "先注册的动作",
            instruction: "保持已注册 handle。",
            shortcut: shortcut(.a)
        )
        try store.save(first)
        let system = FakeSystem()
        system.treatsRegisteredAsUnavailable = true
        let hotKeys = ActionHotKeys(store: store, system: system, existing: { [] })
        var fired: [UUID?] = []
        hotKeys.start { fired.append($0) }

        let firstKey = try XCTUnwrap(first.shortcut)
        let firstCombo = FakeSystem.Combo(shortcut: firstKey)
        let firstHandle = try liveHandle(for: firstKey, in: system)
        XCTAssertTrue(hotKeys.issues.isEmpty)
        XCTAssertEqual(system.probes.filter { $0 == firstCombo }.count, 1)

        let second = KoKAction(
            name: "后来新增的动作",
            instruction: "新增时不应重新试探旧键。",
            shortcut: shortcut(.b)
        )
        try store.save(second)
        await settle()

        let secondKey = try XCTUnwrap(second.shortcut)
        XCTAssertEqual(system.made.count, 2)
        XCTAssertFalse(firstHandle.isPaused, "仍在册的旧组合不能被自己的试探误判成冲突")
        XCTAssertTrue(hotKeys.issues.isEmpty)
        XCTAssertEqual(
            system.probes.filter { $0 == firstCombo }.count,
            1,
            "未变化的旧绑定不应再次调用 isCombinationUsable"
        )
        XCTAssertEqual(
            system.probes.filter {
                $0 == FakeSystem.Combo(shortcut: secondKey)
            }.count,
            1
        )

        firstHandle.pressDown()
        try liveHandle(for: secondKey, in: system).pressDown()
        XCTAssertEqual(fired.compactMap { $0 }, [first.id, second.id])
    }

    func testVoicePlanReloadHoldReleaseAndCancellation() async throws {
        let textStore = try makeEmptyStore()
        let system = FakeSystem()
        let config = EngineConfig(id: UUID(), name: "测试服务", type: .openAICompatible,
                                  apiURL: "https://example.invalid", apiKey: "synthetic-secret", modelName: "demo", isEnabled: true)
        let runtime = VoiceActionRuntime(stream: { messages, _ in
            AsyncThrowingStream { continuation in
                if messages[1].content.contains("想说中文") {
                    continuation.yield(#"{"version":1,"trigger":"hold","source":"microphone","steps":["speech.zh@1","translate.en@1"],"tone":"business","delivery":"insert"}"#)
                } else {
                    continuation.yield("See you tomorrow.")
                }
                continuation.finish()
            }
        })
        let plan = try await runtime.build("想说中文，松手输入商务英文", config: config)
        var item = VoiceActionBinding(id: UUID(), name: "商务英文", plan: plan, shortcut: shortcut(.j),
                                      enabled: true, backend: VoiceRecognitionBackend.system.rawValue,
                                      service: VoiceActionBinding.serviceID(config))
        try VoiceActionStore(defaults: defaults).save(item)
        let data = try XCTUnwrap(defaults.data(forKey: VoiceActionStore.key))
        let archive = String(decoding: data, as: UTF8.self)
        for forbidden in ["synthetic-secret", "想说中文", "example.invalid"] { XCTAssertFalse(archive.contains(forbidden)) }
        let store = VoiceActionStore(defaults: defaults)
        XCTAssertEqual(store.items, [item])
        try item.verify(backend: .system, config: config)
        XCTAssertThrowsError(try item.verify(backend: .builtinHyASR, config: config))
        XCTAssertThrowsError(try item.verify(backend: .system, config: nil))
        var other = config
        other.apiURL += "/changed"
        XCTAssertThrowsError(try item.verify(backend: .system, config: other))
        let keys = ActionHotKeys(store: textStore, system: system, voiceStore: store, existing: { [] })
        var downs: [VoiceActionBinding] = []
        var ups: [UUID] = []
        var cancels: [UUID?] = []
        keys.voiceDown = { downs.append($0) }
        keys.voiceUp = { ups.append($0) }
        keys.voiceCancel = { cancels.append($0) }
        keys.start { _ in XCTFail("不应触发选区读取") }
        XCTAssertThrowsError(try keys.check(item.shortcut, excluding: nil))
        XCTAssertEqual(keys.owner(of: try XCTUnwrap(item.shortcut?.shortcut)), item.name)
        let handle = try liveHandle(for: XCTUnwrap(item.shortcut), in: system)
        let staleUp = handle.keyUpHandler
        handle.keyUpHandler?()
        handle.pressDown()
        handle.pressDown()
        handle.keyUpHandler?()
        handle.keyUpHandler?()
        XCTAssertEqual(downs, [item])
        XCTAssertEqual(ups, [item.id])
        let text = try await runtime.process("明天见", plan: try XCTUnwrap(downs.first?.plan), config: config)
        XCTAssertEqual(text, "See you tomorrow.")
        XCTAssertEqual(plan.delivery, .insert)
        handle.pressDown()
        item.shortcut = shortcut(.k)
        try store.save(item)
        await settle()
        XCTAssertEqual(cancels, [item.id])
        let newHandle = try liveHandle(for: XCTUnwrap(item.shortcut), in: system)
        newHandle.pressDown()
        staleUp?()
        XCTAssertEqual(ups.count, 1)
        keys.setPaused(true)
        XCTAssertEqual(cancels, [item.id, nil])
        keys.setPaused(false)
        newHandle.keyUpHandler?()
        XCTAssertEqual(ups.count, 1)
        newHandle.pressDown()
        item.enabled = false
        try store.save(item)
        await settle()
        XCTAssertTrue(liveHandles(in: system).isEmpty)
        XCTAssertEqual(cancels, [item.id, nil, item.id])
        try store.remove(item.id)
        XCTAssertTrue(VoiceActionStore(defaults: defaults).items.isEmpty)
    }

    func testVoiceHoldCancelledIfRegistrationBecomesInvalid() async throws {
        let text = try makeEmptyStore()
        let system = FakeSystem()
        let store = VoiceActionStore(defaults: defaults)
        let item = VoiceActionBinding(id: UUID(), name: "听写", plan: .init(steps: [.speech]),
            shortcut: shortcut(.k), enabled: true, backend: "system", service: nil)
        try store.save(item)
        var conflicts: [(HotKeyManager.Shortcut, String)] = []
        let keys = ActionHotKeys(store: text, system: system, voiceStore: store, existing: { conflicts })
        var downs = 0
        var cancels: [UUID?] = []
        keys.voiceDown = { _ in downs += 1 }
        keys.voiceCancel = { cancels.append($0) }
        keys.start { _ in XCTFail("unexpected text action") }
        let handle = try liveHandle(for: XCTUnwrap(item.shortcut), in: system)
        handle.pressDown()
        conflicts = [(try XCTUnwrap(item.shortcut?.shortcut), "其他动作")]
        keys.refresh()
        XCTAssertEqual(cancels, [item.id])
        XCTAssertTrue(handle.isPaused)
        XCTAssertNil(handle.keyUpHandler)
        conflicts = []
        keys.refresh()
        try liveHandle(for: XCTUnwrap(item.shortcut), in: system).pressDown()
        XCTAssertEqual(downs, 2)
    }
}
