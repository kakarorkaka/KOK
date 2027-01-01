//
//  ActionStoreTests.swift
//  KoKTests
//
//  只使用合成动作与独立的 UserDefaults suite；不读取真实动作资料，
//  不注册系统热键，也不访问 ActionStore.shared。
//

import XCTest
import AppKit
import HotKey

@MainActor
final class ActionStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "KoKTests-action-store-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    private func makeStore() -> ActionStore {
        let store = ActionStore(defaults: defaults)
        // 用旧版已有五个模板的存档覆盖兼容性、重名、导入容量等回归用例。
        if defaults.object(forKey: ActionStore.storageKey) == nil {
            for template in ActionStore.templates.prefix(5) {
                XCTAssertNoThrow(try store.save(template))
            }
        }
        return store
    }

    func testManualOrderSurvivesRelaunchAndKeepsPinAndUsageSemantics() async throws {
        let store = ActionStore(defaults: defaults)
        let a = KoKAction(name: "A", instruction: "A")
        let b = KoKAction(name: "B", instruction: "B")
        let c = KoKAction(name: "C", instruction: "C")
        var pinned = KoKAction(name: "P", instruction: "P")
        pinned.isPinned = true
        for item in [a, b, c, pinned] { try store.save(item) }
        XCTAssertFalse(try store.move(a.id, to: pinned.id))
        XCTAssertFalse(try store.move(UUID(), to: b.id))
        XCTAssertTrue(try store.move(a.id, to: c.id))
        store.recordUse(id: b.id)
        let reopened = ActionStore(defaults: defaults)
        XCTAssertEqual(reopened.settingsOrder.map(\.name), ["P", "A", "C", "B"])
        XCTAssertEqual(reopened.matching("").map(\.name), ["P", "A", "C", "B"])
        XCTAssertFalse(String(decoding: try reopened.exportData(), as: UTF8.self).contains("manualOrder"))
        try reopened.remove(id: c.id)
        XCTAssertFalse(try XCTUnwrap(reopened.manualOrder).contains(c.id))
        try reopened.restoreAutomaticOrder()
        XCTAssertEqual(reopened.matching("").map(\.name), ["P", "B", "A"])
        XCTAssertNil(ActionStore(defaults: defaults).manualOrder)
    }

    func testCreateRunSaveAndShareLocalRecipe() async throws {
        let store = makeStore()
        try store.save(KoKAction(name: "去空行、去重、加序号", instruction: "不应执行同名 AI 动作"))
        let run = ActionRun { _, _ in
            XCTFail("本机步骤不得调用模型")
            return AsyncThrowingStream { $0.finish() }
        }
        let model = ActionWorkspace(store: store, run: run) { XCTFail("不应读取服务"); return nil }
        model.input = ActionInput(text: "Alice\n\nBob\nAlice")
        model.query = "去空行、去重、加序号"
        model.chooseHighlighted()
        XCTAssertTrue(run.complete)
        XCTAssertEqual(run.output, "1. Alice\n2. Bob")
        var saved = try XCTUnwrap(model.chosen)
        XCTAssertThrowsError(try ActionRun.request(action: saved, text: "test"))
        saved.name = "整理报名表"
        saved.shortcut = shortcut()
        try store.save(saved)
        let restored = makeStore()
        XCTAssertEqual(restored.actions.last, saved)
        let data = try restored.exportData(only: saved.id)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("Alice"))
        XCTAssertEqual(try restored.importData(data), 1)
        let imported = try XCTUnwrap(restored.actions.last)
        XCTAssertFalse(imported.isEnabled)
        XCTAssertNil(imported.shortcut)
        XCTAssertNotEqual(imported.id, saved.id)
        XCTAssertEqual(imported.localSteps, [.removeEmptyLines, .uniqueLines, .numbered])
        XCTAssertThrowsError(try restored.exportData(only: UUID()))
    }

    func testInvalidLocalRecipeCannotFallBackToAI() async throws {
        let store = makeStore()
        for steps in [[], Array(repeating: ActionTextStep.bullets, count: 9)] {
            let invalid = KoKAction.local(steps, name: "无效动作")
            XCTAssertThrowsError(try store.save(invalid))
            XCTAssertFalse(ActionRun().run(action: invalid, text: "text", config: nil))
        }
        var mixed = KoKAction.local([.bullets], name: "混合")
        mixed.instruction = "不允许隐式外发"
        XCTAssertThrowsError(try store.save(mixed))
    }

    private func makeEmptyStore() throws -> ActionStore {
        let store = makeStore()
        for action in store.actions {
            try store.remove(id: action.id)
        }
        return store
    }

    private func shortcut(_ key: Key = .a) -> ActionShortcut {
        ActionShortcut(key: key, modifiers: [.command, .option, .control, .shift])
    }

    private var storedData: Data? {
        defaults.data(forKey: ActionStore.storageKey)
    }

    private func assertChineseError<T>(
        _ expression: @autoclosure () throws -> T,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try expression(), file: file, line: line) { error in
            XCTAssertTrue(error is LocalizedError, "应抛出 LocalizedError", file: file, line: line)
            XCTAssertNonEmpty(error.localizedDescription, file: file, line: line)
            XCTAssertTrue(
                error.localizedDescription.unicodeScalars.contains {
                    (0x4E00...0x9FFF).contains($0.value)
                },
                "错误说明应为中文：\(error.localizedDescription)",
                file: file,
                line: line
            )
        }
    }

    private func XCTAssertNonEmpty(
        _ value: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertFalse(value.isEmpty, file: file, line: line)
    }

    // MARK: - 默认模板与基本持久化

    func testDiscoveryPreviewDoesNotInstallOrRunSharedActions() async throws {
        let store = ActionStore(defaults: defaults)
        let action = ActionIdea.textDraft("去空行、去重、加序号")
        XCTAssertTrue(action.isLocal)
        XCTAssertTrue(ActionIdea.usesVoice("把我说的话整理成待办清单"))
        XCTAssertFalse(ActionIdea.usesVoice("选中文字，生成摘要"))
        XCTAssertTrue(ActionIdea.textDraft("帮我改写成英文").instruction.contains("英文"))
        let run = ActionRun()
        XCTAssertTrue(run.run(action: action, text: "甲\n\n甲\n乙", config: nil))
        XCTAssertEqual(run.output, "1. 甲\n2. 乙")
        try store.save(action)
        let before = storedData
        let data = try store.exportData(only: action.id)
        let preview = try XCTUnwrap(store.previewImport(data).first)
        XCTAssertNotEqual(preview.id, action.id)
        XCTAssertFalse(preview.isEnabled)
        XCTAssertNil(preview.shortcut)
        XCTAssertEqual(preview.localSteps, action.localSteps)
        XCTAssertThrowsError(try store.previewImport(Data("not JSON".utf8)))
        XCTAssertEqual(storedData, before)
        XCTAssertEqual(store.actions, [action])
    }

    func testFreshInstallLeavesTemplatesInDiscovery() async throws {
        let store = ActionStore(defaults: defaults)
        XCTAssertTrue(store.actions.isEmpty)
        XCTAssertNil(store.paletteShortcut)
        XCTAssertNil(store.loadIssue)
        XCTAssertNil(defaults.object(forKey: ActionStore.storageKey), "只读取不应写坏首装资料")

        let templates = ActionStore.templates
        XCTAssertGreaterThanOrEqual(templates.count, 8)
        XCTAssertEqual(Set(templates.map(\.name)).count, templates.count)
        XCTAssertEqual(Set(ActionStore.templates.map(\.id)).count, templates.count)
        for template in templates {
            XCTAssertNoThrow(try ActionStore.validate(template))
            XCTAssertNil(template.shortcut)
            XCTAssertTrue(template.isEnabled)
            XCTAssertFalse(template.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    func testSaveUpdatesByIdAndPersistsAcrossInstances() async throws {
        let store = makeStore()
        let id = UUID()
        let first = KoKAction(id: id, name: "日报草稿", instruction: "整理今天的进展")
        try store.save(first)
        XCTAssertEqual(store.actions.count, 6)
        XCTAssertEqual(store.actions.last, first)

        let updated = KoKAction(
            id: id,
            name: "日报成稿",
            instruction: "整理并检查今天的进展",
            isEnabled: false,
            isPinned: true,
            allowsReplacement: true
        )
        try store.save(updated)
        XCTAssertEqual(store.actions.filter { $0.id == id }.count, 1)
        XCTAssertEqual(store.actions.last, updated)
        XCTAssertEqual(store.actions.count, 6)
        XCTAssertEqual(makeStore().actions, store.actions)

        try store.remove(id: id)
        XCTAssertFalse(store.actions.contains { $0.id == id })
        XCTAssertEqual(store.actions.count, 5)
        XCTAssertEqual(makeStore().actions, store.actions)

        assertChineseError(try store.remove(id: id))
        XCTAssertEqual(store.actions.count, 5)
    }

    func testValidationCoversNameInstructionAndShortcut() async throws {
        let store = ActionStore(defaults: defaults)

        assertChineseError(try store.save(KoKAction(name: "  \n", instruction: "内容")))
        assertChineseError(try store.save(
            KoKAction(name: String(repeating: "名", count: 33), instruction: "内容")
        ))
        assertChineseError(try store.save(KoKAction(name: "空指令", instruction: " \t\n")))
        assertChineseError(try store.save(
            KoKAction(name: "超长指令", instruction: String(repeating: "文", count: 4001))
        ))

        let invalidShortcut = ActionShortcut(key: .a, modifiers: [])
        assertChineseError(try store.save(
            KoKAction(name: "坏快捷键", instruction: "内容", shortcut: invalidShortcut)
        ))
        XCTAssertTrue(store.actions.isEmpty)
        XCTAssertNil(storedData)

        let boundary = KoKAction(
            name: String(repeating: "名", count: 32),
            instruction: String(repeating: "文", count: 4000)
        )
        XCTAssertNoThrow(try ActionStore.validate(boundary))
        try store.save(boundary)
        XCTAssertEqual(store.actions, [boundary])
        XCTAssertEqual(store.actions.last?.id, boundary.id)
    }

    // MARK: - 重名、重复标识与键冲突

    func testSaveRejectsDuplicateNamesAndShortcutConflictsWithoutChanges() async throws {
        let store = makeStore()
        let first = KoKAction(
            name: "同义改写",
            instruction: "第一种做法",
            shortcut: shortcut(.a)
        )
        try store.save(first)
        let baseline = try XCTUnwrap(storedData)

        let duplicateName = KoKAction(
            name: " 同义改写 ",
            instruction: "第二种做法",
            shortcut: shortcut(.b)
        )
        assertChineseError(try store.save(duplicateName))
        XCTAssertEqual(storedData, baseline)
        XCTAssertEqual(store.actions, makeStore().actions)

        let duplicateShortcut = KoKAction(
            name: "另一个名字",
            instruction: "第二种做法",
            shortcut: shortcut(.a)
        )
        assertChineseError(try store.save(duplicateShortcut))

        let disabledConflict = KoKAction(
            name: "停用但保留键",
            instruction: "第二种做法",
            shortcut: shortcut(.a),
            isEnabled: false
        )
        assertChineseError(try store.save(disabledConflict))
        XCTAssertEqual(storedData, baseline)
        XCTAssertEqual(store.actions.count, 6)

        let updated = KoKAction(
            id: first.id,
            name: first.name,
            instruction: "已更新",
            shortcut: first.shortcut
        )
        XCTAssertNoThrow(try store.save(updated))
        XCTAssertEqual(store.actions.first { $0.id == first.id }, updated)
        XCTAssertNotEqual(storedData, baseline)
    }

    func testPaletteShortcutValidatesPersistsAndRejectsConflicts() async throws {
        let store = makeStore()
        let first = shortcut(.a)
        let second = shortcut(.b)

        assertChineseError(try store.setPaletteShortcut(
            ActionShortcut(key: .c, modifiers: [])
        ))
        XCTAssertNil(store.paletteShortcut)

        try store.setPaletteShortcut(first)
        XCTAssertEqual(store.paletteShortcut, first)
        XCTAssertEqual(makeStore().paletteShortcut, first)

        let conflicting = KoKAction(
            name: "占用面板键",
            instruction: "测试",
            shortcut: first
        )
        assertChineseError(try store.save(conflicting))
        XCTAssertFalse(store.actions.contains { $0.id == conflicting.id })

        let ownShortcut = KoKAction(
            name: "自有快捷键",
            instruction: "测试",
            shortcut: second
        )
        try store.save(ownShortcut)
        assertChineseError(try store.setPaletteShortcut(second))
        XCTAssertEqual(store.paletteShortcut, first)

        let updated = KoKAction(
            id: ownShortcut.id,
            name: ownShortcut.name,
            instruction: ownShortcut.instruction,
            shortcut: first
        )
        assertChineseError(try store.save(updated))
        XCTAssertEqual(store.actions.first { $0.id == ownShortcut.id }, ownShortcut)

        try store.setPaletteShortcut(nil)
        XCTAssertNil(store.paletteShortcut)
        XCTAssertNil(makeStore().paletteShortcut)

        try store.save(updated)
        XCTAssertEqual(store.actions.first { $0.id == ownShortcut.id }, updated)
        XCTAssertEqual(makeStore().actions.first { $0.id == ownShortcut.id }, updated)
    }

    // MARK: - 搜索与排序

    func testMatchingFiltersDisabledAndOrdersPinnedThenRecentThenOriginal() async throws {
        let store = try makeEmptyStore()
        let pinnedOld = KoKAction(
            name: "排序 置顶旧",
            instruction: "唯一指令甲",
            isPinned: true
        )
        let plainFirst = KoKAction(name: "排序 普通先", instruction: "内容")
        let recent = KoKAction(name: "排序 最近", instruction: "内容")
        let pinnedNew = KoKAction(name: "排序 置顶新", instruction: "内容", isPinned: true)
        let disabled = KoKAction(
            name: "排序 停用",
            instruction: "内容",
            isEnabled: false,
            isPinned: true
        )
        let plainLast = KoKAction(name: "排序 普通后", instruction: "内容")

        for action in [pinnedOld, plainFirst, recent, pinnedNew, disabled, plainLast] {
            try store.save(action)
        }
        store.recordUse(id: plainFirst.id)
        store.recordUse(id: pinnedNew.id)
        store.recordUse(id: recent.id)
        store.recordUse(id: disabled.id)
        store.recordUse(id: UUID())

        let expected = [pinnedNew.id, pinnedOld.id, recent.id, plainFirst.id, plainLast.id]
        XCTAssertEqual(store.matching("排序").map(\.id), expected)
        XCTAssertEqual(store.matching("最近 排序").map(\.id), [recent.id])
        XCTAssertEqual(store.matching("").map(\.id), expected)
        XCTAssertTrue(store.matching("唯一指令甲").isEmpty, "只按名称搜索")
        XCTAssertEqual(makeStore().matching("排序").map(\.id), expected, "最近使用应跨实例保留")
    }

    func testMatchingUsesPersonalSearchNameRules() async throws {
        let store = try makeEmptyStore()
        let english = KoKAction(
            name: "Plan Review",
            instruction: "instruction keyword"
        )
        let chinese = KoKAction(name: "计划复盘", instruction: "plan review")
        try store.save(english)
        try store.save(chinese)

        XCTAssertEqual(store.matching("review plan").map(\.id), [english.id])
        XCTAssertEqual(store.matching("计划　复盘").map(\.id), [chinese.id])
        XCTAssertTrue(store.matching("instruction keyword").isEmpty)
    }

    // MARK: - 导出与导入

    func testExportOmitsShortcutsAndUsageAndImportAppendsDisabledFreshCopies() async throws {
        let store = try makeEmptyStore()
        let source = KoKAction(
            name: "导出动作",
            instruction: "导出内容",
            shortcut: shortcut(.a),
            isPinned: true,
            allowsReplacement: true
        )
        try store.save(source)
        store.recordUse(id: source.id)

        let exported = try store.exportData()
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: exported) as? [String: Any]
        )
        XCTAssertEqual(Set(object.keys), Set(["version", "actions"]))
        XCTAssertEqual(object["version"] as? Int, 1)
        var items = try XCTUnwrap(object["actions"] as? [[String: Any]])
        XCTAssertEqual(items.count, 1)
        XCTAssertNil(items[0]["shortcut"])
        XCTAssertNil(items[0]["usage"])
        XCTAssertNil(items[0]["lastUsedAt"])
        XCTAssertNil(items[0]["sequence"])
        XCTAssertNil(object["paletteShortcut"])
        XCTAssertNil(object["usage"])

        // 即使输入多带了快捷键字段，导入也应忽略并去掉它。
        items[0]["shortcut"] = ["key": "ignored", "modifiers": 0]
        items[0]["isEnabled"] = true
        var importObject = object
        importObject["actions"] = items
        let importPayload = try JSONSerialization.data(withJSONObject: importObject)

        let otherSuite = "KoKTests-action-import-\(UUID().uuidString)"
        let otherDefaults = try XCTUnwrap(UserDefaults(suiteName: otherSuite))
        defer { otherDefaults.removePersistentDomain(forName: otherSuite) }
        let destination = ActionStore(defaults: otherDefaults)
        for action in destination.actions {
            try destination.remove(id: action.id)
        }

        let count = try destination.importData(importPayload)
        XCTAssertEqual(count, 1)
        let imported = try XCTUnwrap(destination.actions.first)
        XCTAssertEqual(destination.actions.count, 1)
        XCTAssertNotEqual(imported.id, source.id)
        XCTAssertEqual(imported.name, source.name)
        XCTAssertEqual(imported.instruction, source.instruction)
        XCTAssertTrue(imported.isPinned)
        XCTAssertTrue(imported.allowsReplacement)
        XCTAssertFalse(imported.isEnabled)
        XCTAssertNil(imported.shortcut)
        XCTAssertNil(destination.paletteShortcut)
        XCTAssertEqual(ActionStore(defaults: otherDefaults).actions, [imported])
    }

    func testImportAutoNumbersSameNamesAndKeepsExistingActionsUnchanged() async throws {
        let store = makeStore()
        let before = store.actions
        let exported = try store.exportData()
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: exported) as? [String: Any]
        )
        let items = try XCTUnwrap(object["actions"] as? [[String: Any]])
        let base = try XCTUnwrap(items.first { ($0["name"] as? String) == "润色表达" })
        var copy = base
        copy["id"] = UUID().uuidString
        var duplicateObject = object
        duplicateObject["actions"] = [base, copy]
        let duplicatePayload = try JSONSerialization.data(withJSONObject: duplicateObject)

        let count = try store.importData(duplicatePayload)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(Array(store.actions.prefix(before.count)), before)
        let imported = Array(store.actions.suffix(2))
        XCTAssertEqual(imported.map(\.name), ["润色表达（2）", "润色表达（3）"])
        XCTAssertTrue(imported.allSatisfy { !$0.isEnabled && $0.shortcut == nil })
        XCTAssertEqual(Set(imported.map(\.id)).count, 2)
        XCTAssertFalse(imported.contains { candidate in before.contains { $0.id == candidate.id } })
        XCTAssertEqual(makeStore().actions, store.actions)
    }

    func testImportRejectsBadInputsAtomically() async throws {
        let store = makeStore()
        let baselineIDs = store.actions.map(\.id)
        let baselineData = storedData

        let oversized = Data(repeating: 0x20, count: 5 * 1024 * 1024 + 1)
        assertChineseError(try store.importData(oversized))
        XCTAssertEqual(store.actions.map(\.id), baselineIDs)
        XCTAssertEqual(storedData, baselineData)

        let tooMany = try importPayload(count: 201)
        assertChineseError(try store.importData(tooMany))
        XCTAssertEqual(store.actions.map(\.id), baselineIDs)
        XCTAssertEqual(storedData, baselineData)

        let duplicateID = UUID()
        let duplicateIDs = try importPayload(actions: [
            portableAction(id: duplicateID, name: "甲"),
            portableAction(id: duplicateID, name: "乙")
        ])
        assertChineseError(try store.importData(duplicateIDs))
        XCTAssertEqual(store.actions.map(\.id), baselineIDs)
        XCTAssertEqual(storedData, baselineData)

        let unsupported = try JSONSerialization.data(withJSONObject: [
            "version": 2,
            "actions": []
        ])
        assertChineseError(try store.importData(unsupported))

        let invalidRows = try importPayload(actions: [
            portableAction(name: "先来的合法动作"),
            portableAction(name: "   ")
        ])
        assertChineseError(try store.importData(invalidRows))
        XCTAssertFalse(store.actions.contains { $0.name == "先来的合法动作" })
        XCTAssertEqual(store.actions.map(\.id), baselineIDs)
        XCTAssertEqual(storedData, baselineData)

        assertChineseError(try store.importData(Data("{".utf8)))
        XCTAssertEqual(storedData, baselineData)

        let empty = try importPayload(actions: [])
        XCTAssertEqual(try store.importData(empty), 0)
        XCTAssertEqual(storedData, baselineData)
    }

    func testImportRespectsTheSharedTwoHundredActionLimit() async throws {
        let store = makeStore()
        let baselineIDs = store.actions.map(\.id)

        assertChineseError(try store.importData(try importPayload(count: 196)))
        XCTAssertEqual(store.actions.map(\.id), baselineIDs)

        XCTAssertEqual(try store.importData(try importPayload(count: 195)), 195)
        XCTAssertEqual(store.actions.count, 200)
        let fullData = try XCTUnwrap(storedData)

        assertChineseError(try store.importData(try importPayload(
            actions: [portableAction(name: "加一")]
        )))
        XCTAssertEqual(store.actions.count, 200)
        XCTAssertEqual(storedData, fullData)

        let exported = try store.exportData()
        let otherSuite = "KoKTests-action-cap-\(UUID().uuidString)"
        let otherDefaults = try XCTUnwrap(UserDefaults(suiteName: otherSuite))
        defer { otherDefaults.removePersistentDomain(forName: otherSuite) }
        let destination = ActionStore(defaults: otherDefaults)
        for action in destination.actions {
            try destination.remove(id: action.id)
        }

        let importedCount = try destination.importData(exported)
        XCTAssertEqual(importedCount, 200)
        XCTAssertEqual(destination.actions.count, 200)
        XCTAssertTrue(destination.actions.allSatisfy { !$0.isEnabled && $0.shortcut == nil })
        XCTAssertEqual(ActionStore(defaults: otherDefaults).actions, destination.actions)
        XCTAssertNil(ActionStore(defaults: otherDefaults).paletteShortcut)
    }

    // MARK: - 损坏、版本和只读保护

    func testCorruptOrUnsupportedLocalDataIsReadOnlyAndNeverOverwritten() async throws {
        let rawValues: [Any] = [
            Data("{not-json".utf8),
            Data("{\"version\":99,\"actions\":[]}".utf8),
            "not-action-data"
        ]

        for raw in rawValues {
            defaults.removePersistentDomain(forName: suiteName)
            defaults.set(raw, forKey: ActionStore.storageKey)

            let store = ActionStore(defaults: defaults)
            XCTAssertTrue(store.actions.isEmpty)
            XCTAssertNil(store.paletteShortcut)
            XCTAssertNotNil(store.loadIssue)
            let issue = try XCTUnwrap(store.loadIssue)
            XCTAssertTrue(issue.contains("未被覆盖"))

            assertChineseError(try store.save(KoKAction(name: "不能保存", instruction: "不能保存")))
            assertChineseError(try store.remove(id: UUID()))
            assertChineseError(try store.setPaletteShortcut(shortcut()))
            assertChineseError(try store.importData(try importPayload(actions: [
                portableAction(name: "不能导入")
            ])))
            assertChineseError(try store.exportData())
            store.recordUse(id: UUID())

            XCTAssertTrue(store.actions.isEmpty)
            if let data = raw as? Data {
                XCTAssertEqual(defaults.data(forKey: ActionStore.storageKey), data)
            } else {
                XCTAssertEqual(defaults.string(forKey: ActionStore.storageKey), raw as? String)
            }
        }
    }

    func testLoadingRejectsInconsistentLocalActionsWithoutOverwriting() async throws {
        let source = makeStore()
        let action = KoKAction(
            name: "源动作",
            instruction: "源指令",
            shortcut: shortcut(.a)
        )
        try source.save(action)
        let raw = try XCTUnwrap(storedData)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: raw) as? [String: Any]
        )
        let items = try XCTUnwrap(object["actions"] as? [[String: Any]])
        let stored = try XCTUnwrap(items.first { ($0["name"] as? String) == action.name })

        var sameID = stored
        sameID["name"] = "重复标识"
        var sameName = stored
        sameName["id"] = UUID().uuidString
        sameName.removeValue(forKey: "shortcut")
        var sameShortcut = stored
        sameShortcut["id"] = UUID().uuidString
        sameShortcut["name"] = "重复快捷键"

        let cases: [(String, [[String: Any]])] = [
            ("重复标识", [stored, sameID]),
            ("重名", [stored, sameName]),
            ("键冲突", [stored, sameShortcut])
        ]

        for (label, actions) in cases {
            var mutated = object
            mutated["actions"] = actions
            let data = try JSONSerialization.data(withJSONObject: mutated, options: [.sortedKeys])
            defaults.set(data, forKey: ActionStore.storageKey)

            let store = ActionStore(defaults: defaults)
            XCTAssertTrue(store.actions.isEmpty, "\(label) 不应被加载")
            XCTAssertNil(store.paletteShortcut)
            XCTAssertNotNil(store.loadIssue, "\(label) 应报告载入问题")
            XCTAssertEqual(defaults.data(forKey: ActionStore.storageKey), data)

            assertChineseError(try store.save(KoKAction(name: "保存会覆盖", instruction: "内容")))
            XCTAssertEqual(defaults.data(forKey: ActionStore.storageKey), data)
            XCTAssertTrue(store.actions.isEmpty)
        }
    }

    // MARK: - 合成导入资料

    private func portableAction(
        id: UUID = UUID(),
        name: String,
        instruction: String = "请处理这段合成内容。",
        isEnabled: Bool = true,
        isPinned: Bool = false,
        allowsReplacement: Bool = false
    ) -> [String: Any] {
        [
            "id": id.uuidString,
            "name": name,
            "instruction": instruction,
            "isEnabled": isEnabled,
            "isPinned": isPinned,
            "allowsReplacement": allowsReplacement
        ]
    }

    private func importPayload(actions: [[String: Any]], version: Int = 1) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: ["version": version, "actions": actions],
            options: [.sortedKeys]
        )
    }

    private func importPayload(count: Int) throws -> Data {
        let actions = (0..<count).map { index in
            portableAction(name: "批量动作 \(index)")
        }
        return try importPayload(actions: actions)
    }
}
