//
//  WriteBackTests.swift
//  KoKTests
//
//  共用写回路径（WriteBack）的三条铁律：
//  1. 目标没回到前台就不粘——宁可返回失败，也不让文字落进别的窗口
//  2. 剪贴板用完必须还回去，而且只在「还是我们写进去的那一版」时才还
//  3. 任何一步失败都要如实返回
//
//  测试不激活别的 App、不发 ⌘V、不动用户的通用剪贴板：
//  环境里的每个系统能力都换成假的，剪贴板用独立命名的那一块。
//

import XCTest
import AppKit

@MainActor
final class WriteBackTests: XCTestCase {

    private var pasteboard: NSPasteboard!
    private var target: NSRunningApplication!

    override func setUp() async throws {
        try await super.setUp()
        pasteboard = NSPasteboard(name: NSPasteboard.Name("KoKTests-writeback-\(UUID().uuidString)"))
        // xctest 进程自己拿不到 NSRunningApplication，借一个真的当目标：
        // 写回全程用假环境，不会真的激活它、也不会往里面粘贴。
        guard let app = NSWorkspace.shared.frontmostApplication
            ?? NSWorkspace.shared.runningApplications.first(where: { !$0.isTerminated }) else {
            throw XCTSkip("这台机器上没有可用的 App，无法构造写回目标")
        }
        target = app
    }

    override func tearDown() async throws {
        pasteboard.clearContents()
        try await super.tearDown()
    }

    // MARK: - 成功路径

    func testDictationWithoutAXRangePastesOnce() async {
        let focus = DictationFocus(pid: target.processIdentifier)
        var pasted = 0
        var env = environment(paste: {
            pasted += 1
            XCTAssertEqual(self.pasteboard.string(forType: .string), "中文 KoK")
        })
        env.mayActivate = false
        env.hasInsertionPoint = { focus.permits(DictationFocus(pid: $0), inputUnchanged: true) }
        let result = await WriteBack.write("中文 KoK", into: target, pasteboard: pasteboard, environment: env)
        XCTAssertEqual(result, .written)
        XCTAssertEqual(pasted, 1)
    }

    func testDictationBlocksChangedFocusAndKnownSelection() {
        let focus = DictationFocus(pid: 1)
        XCTAssertFalse(focus.permits(focus, inputUnchanged: false))
        XCTAssertFalse(focus.permits(.init(pid: 2), inputUnchanged: true))
        XCTAssertFalse(focus.permits(.init(pid: 1, blocked: true), inputUnchanged: true))
        let selected = DictationFocus(pid: 1, range: NSRange(location: 2, length: 3))
        XCTAssertFalse(selected.permits(selected, inputUnchanged: true))
        let caret = DictationFocus(pid: 1, range: NSRange(location: 2, length: 0))
        XCTAssertFalse(caret.permits(focus, inputUnchanged: true))
        XCTAssertFalse(caret.permits(.init(pid: 1, range: NSRange(location: 3, length: 0)), inputUnchanged: true))
        XCTAssertTrue(caret.permits(caret, inputUnchanged: true))
    }

    func testDictationNeverReactivatesPreviousApp() async {
        var env = WriteBack.Environment.targetAlreadyFocused
        env.isAccessibilityTrusted = { true }
        env.isSecureInputEnabled = { false }
        env.frontmost = { nil }
        env.activate = { _ in XCTFail("不能抢回焦点") }
        env.paste = { XCTFail("不能粘贴") }
        let before = pasteboard.changeCount
        let result = await WriteBack.write("测试", into: target, origin: .preview(source: "", app: target),
                                           pasteboard: pasteboard, environment: env)
        XCTAssertEqual(result, .notActivated)
        XCTAssertEqual(pasteboard.changeCount, before)
    }

    func testWritesIntoTargetAndRestoresUserClipboard() async throws {
        pasteboard.clearContents()
        pasteboard.setString("用户原来复制的内容", forType: .string)

        var pasted = 0
        var pastedText: String?
        let environment = WriteBack.Environment(
            isAccessibilityTrusted: { true },
            isSecureInputEnabled: { false },
            frontmost: { [target] in target },
            activate: { _ in XCTFail("目标已在前台，不该再激活") },
            paste: {
                pasted += 1
                pastedText = self.pasteboard.string(forType: .string)
            },
            hasInsertionPoint: { _ in true },
            settleDelay: 0,
            clipboardRestoreDelay: 0.05
        )

        let outcome = await WriteBack.write("写回去的文字", into: target, pasteboard: pasteboard, environment: environment)

        XCTAssertEqual(outcome, .written)
        XCTAssertEqual(pasted, 1, "应该粘贴一次")
        XCTAssertEqual(pastedText, "写回去的文字", "粘贴那一刻剪贴板里必须是我们的文字")

        try await waitUntil { self.pasteboard.string(forType: .string) == "用户原来复制的内容" }
    }

    func testActivatesTargetWhenItIsNotFrontmost() async throws {
        var activated = 0
        var frontmostCalls = 0
        // 前两次报告「不是目标」（激活前的检查 + 激活后第一次轮询），之后目标回到前台
        let environment = WriteBack.Environment(
            isAccessibilityTrusted: { true },
            isSecureInputEnabled: { false },
            frontmost: { [target] in
                frontmostCalls += 1
                return frontmostCalls <= 2 ? nil : target
            },
            activate: { _ in activated += 1 },
            paste: {},
            hasInsertionPoint: { _ in true },
            activationTimeout: 1,
            activationPollInterval: 0.01,
            settleDelay: 0,
            clipboardRestoreDelay: 0.05
        )

        let outcome = await WriteBack.write("文字", into: target, pasteboard: pasteboard, environment: environment)

        XCTAssertEqual(outcome, .written)
        XCTAssertEqual(activated, 1, "目标不在前台时应该激活它")
    }

    func testAnswerRefusesSelectionOrUnknownCaretWithoutBorrowingClipboard() async {
        var env = environment(paste: { XCTFail("没有确认插入点时不能粘贴") })
        env.hasInsertionPoint = { _ in false }
        let original = pasteboard.changeCount
        let outcome = await WriteBack.write("回答", into: target, mode: .insertAtCaret,
                                           pasteboard: pasteboard, environment: env)
        XCTAssertEqual(outcome, .notActivated)
        XCTAssertEqual(pasteboard.changeCount, original)
    }

    func testAnswerRechecksTargetAfterCaretLookup() async {
        var env = environment(paste: { XCTFail("复核期间切走了，不能粘贴") })
        var focused = true
        env.frontmost = { [target] in focused ? target : nil }
        env.hasInsertionPoint = { _ in focused = false; return true }
        let outcome = await WriteBack.write("回答", into: target, mode: .insertAtCaret,
                                           pasteboard: pasteboard, environment: env)
        XCTAssertEqual(outcome, .notActivated)
    }

    func testReplacementRequiresItsOwnVerifiedSelection() async {
        var checks = 0
        var pasted = 0
        var env = environment(paste: { pasted += 1 })
        env.hasInsertionPoint = { [target] pid in
            checks += 1
            XCTAssertEqual(pid, target?.processIdentifier)
            return true
        }
        let missing = await WriteBack.write("文字", into: target, mode: .replaceSelection,
                                            pasteboard: pasteboard, environment: env)
        XCTAssertEqual(missing, .notActivated)
        let selection = WriteBackTarget.preview(source: "original", app: target)
        env.verifyOrigin = { $0 == selection }
        for mode in [WriteBack.Mode.insertAtCaret, .replaceSelection] {
            let outcome = await WriteBack.write("文字", into: target, mode: mode,
                                               origin: mode == .replaceSelection ? selection : nil,
                                               pasteboard: pasteboard, environment: env)
            XCTAssertEqual(outcome, .written)
        }
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(pasted, 2)
    }

    func testWrongSelectionTextRangeOrModeNeverBorrowsClipboard() async {
        let original = WriteBackTarget.preview(source: "one", app: target, location: 2)
        var env = environment(paste: { XCTFail("原选区已变化") })
        env.verifyOrigin = { $0 == original }
        let before = pasteboard.changeCount
        for mismatch in [WriteBackTarget.preview(source: "two", app: target, location: 2),
                         .preview(source: "one", app: target, location: 3),
                         .preview(source: "", app: target, location: 2)] {
            let result = await WriteBack.write("译文", into: target, mode: .replaceSelection, origin: mismatch,
                                               pasteboard: pasteboard, environment: env)
            XCTAssertEqual(result, .notActivated)
        }
        XCTAssertEqual(pasteboard.changeCount, before)
    }

    // MARK: - 失败路径：一律不粘

    func testNoTargetWhenAppIsMissing() async {
        var pasted = 0
        let environment = environment(paste: { pasted += 1 })

        let outcome = await WriteBack.write("文字", into: nil, pasteboard: pasteboard, environment: environment)

        XCTAssertEqual(outcome, .noTarget)
        XCTAssertEqual(pasted, 0, "没有目标就绝不能粘贴")
    }

    func testNeedsAccessibilityWhenNotTrusted() async {
        var pasted = 0
        let environment = environment(
            isAccessibilityTrusted: { false },
            paste: { pasted += 1 }
        )

        let outcome = await WriteBack.write("文字", into: target, pasteboard: pasteboard, environment: environment)

        XCTAssertEqual(outcome, .needsAccessibility)
        XCTAssertEqual(pasted, 0)
    }

    func testSecureInputIsNeverPastedInto() async {
        var pasted = 0
        let environment = environment(
            isSecureInputEnabled: { true },
            paste: { pasted += 1 }
        )

        let outcome = await WriteBack.write("文字", into: target, pasteboard: pasteboard, environment: environment)

        XCTAssertEqual(outcome, .secureInput)
        XCTAssertEqual(pasted, 0, "密码框里不能模拟粘贴")
    }

    func testDoesNotPasteWhenTargetNeverComesToFront() async {
        var pasted = 0
        let environment = WriteBack.Environment(
            isAccessibilityTrusted: { true },
            isSecureInputEnabled: { false },
            frontmost: { nil },
            activate: { _ in },
            paste: { pasted += 1 },
            activationTimeout: 0.2,
            activationPollInterval: 0.01,
            settleDelay: 0,
            clipboardRestoreDelay: 0.05
        )

        let outcome = await WriteBack.write("文字", into: target, pasteboard: pasteboard, environment: environment)

        XCTAssertEqual(outcome, .notActivated)
        XCTAssertEqual(pasted, 0, "目标没回到前台就不粘，文字不能落进别的窗口")
    }

    func testDoesNotPasteWhenTargetLostFocusDuringSettle() async {
        var pasted = 0
        var frontmostCalls = 0
        // 激活成功（第二次检查通过），但等 settle 的这段时间里用户切走了
        let environment = WriteBack.Environment(
            isAccessibilityTrusted: { true },
            isSecureInputEnabled: { false },
            frontmost: { [target] in
                frontmostCalls += 1
                return frontmostCalls == 2 ? target : nil
            },
            activate: { _ in },
            paste: { pasted += 1 },
            activationTimeout: 0.5,
            activationPollInterval: 0.01,
            settleDelay: 0.05,
            clipboardRestoreDelay: 0.05
        )

        let outcome = await WriteBack.write("文字", into: target, pasteboard: pasteboard, environment: environment)

        XCTAssertEqual(outcome, .notActivated)
        XCTAssertEqual(pasted, 0)
    }

    // MARK: - 剪贴板只在「还是我们写的那一版」时才还

    func testKeepsNewerUserClipboardInsteadOfRestoringOurs() async throws {
        pasteboard.clearContents()
        pasteboard.setString("用户原来复制的内容", forType: .string)

        let environment = environment(
            paste: {
                // 粘贴之后、恢复之前，用户自己又复制了别的东西
                self.pasteboard.clearContents()
                self.pasteboard.setString("用户后来复制的内容", forType: .string)
            },
            clipboardRestoreDelay: 0.05
        )

        let outcome = await WriteBack.write("写回去的文字", into: target, pasteboard: pasteboard, environment: environment)
        XCTAssertEqual(outcome, .written)

        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(
            pasteboard.string(forType: .string),
            "用户后来复制的内容",
            "用户后来复制的内容不能被我们覆盖"
        )
    }

    func testClipboardChangeDuringCaretCheckAbortsWithoutPasting() async {
        var env = environment(paste: { XCTFail("不能覆盖新复制的内容") })
        env.hasInsertionPoint = { _ in
            self.pasteboard.clearContents()
            self.pasteboard.setString("新内容", forType: .string)
            return true
        }
        let result = await WriteBack.write("草稿", into: target, pasteboard: pasteboard, environment: env)
        XCTAssertEqual(result, .notActivated)
        XCTAssertEqual(pasteboard.string(forType: .string), "新内容")
    }

    func testPermissionRevokedDuringCaretCheckBlocksPaste() async {
        var trusted = true
        var env = environment(isAccessibilityTrusted: { trusted }, paste: { XCTFail("权限已撤回") })
        env.hasInsertionPoint = { _ in trusted = false; return true }
        let before = pasteboard.changeCount
        let result = await WriteBack.write("草稿", into: target, pasteboard: pasteboard, environment: env)
        XCTAssertEqual(result, .needsAccessibility)
        XCTAssertEqual(pasteboard.changeCount, before)
    }

    func testOverlappingRestoresNeverLeaveATemporaryDraft() async throws {
        pasteboard.clearContents()
        pasteboard.setString("用户原文", forType: .string)
        var submitted: [String] = []
        let env = environment(paste: {
            submitted.append(self.pasteboard.string(forType: .string) ?? "")
        }, clipboardRestoreDelay: 0.08)
        for i in 0..<3 {
            let outcome = await WriteBack.write("草稿\(i)", into: target, pasteboard: pasteboard, environment: env)
            XCTAssertEqual(outcome, .written)
        }
        XCTAssertEqual(submitted, ["草稿0", "草稿1", "草稿2"])
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(pasteboard.string(forType: .string), "用户原文")
    }

    func testRepeatedWritesKeepLatestExternalCopyAcrossRestoreWindows() async throws {
        var count = 0
        let env = environment(paste: { count += 1 }, clipboardRestoreDelay: 0.08)
        for group in 0..<50 {
            pasteboard.clearContents()
            pasteboard.setString("外部复制\(group)", forType: .string)
            for index in 0..<10 {
                let outcome = await WriteBack.write("草稿\(index)", into: target, pasteboard: pasteboard, environment: env)
                XCTAssertEqual(outcome, .written)
            }
            await Task.yield()
        }
        XCTAssertEqual(count, 500)
        try await waitUntil { self.pasteboard.string(forType: .string) == "外部复制49" }
    }

    #if DEBUG
    func testPendingPasteCanOnlyUseBoundedNonemptyText() {
        XCTAssertEqual(WriteBackTarget.preview(source: "  新选区\n").selectedText, "新选区")
        XCTAssertNil(WriteBackTarget.preview(source: "").selectedText)
        XCTAssertNil(WriteBackTarget.preview(source: "   ").selectedText)
        XCTAssertNil(WriteBackTarget.preview(source: " \u{FFFC}\n\u{FFFC}").selectedText)
        XCTAssertEqual(WriteBackTarget.preview(source: "插图\u{FFFC}").selectedText, "插图\u{FFFC}")
        XCTAssertNil(WriteBackTarget.preview(source: String(repeating: "a", count: SelectionProvider.maxTextLength + 1)).selectedText)
    }
    #endif

    func testSelectionWaitsForTemporaryPasteAndKeepsNewCopies() async {
        let env = environment(clipboardRestoreDelay: 0.04)
        pasteboard.clearContents()
        pasteboard.setString("原来的内容", forType: .string)
        await WriteBack.write("临时译文", into: target, pasteboard: pasteboard, environment: env)
        let snapshot = WriteBack.originalSnapshot(on: pasteboard)
        await WriteBack.waitForPendingPaste(on: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "原来的内容")
        await WriteBack.write("下一次", into: target, pasteboard: pasteboard, environment: env)
        let temporary = pasteboard.changeCount
        pasteboard.clearContents()
        pasteboard.setString("用户刚复制的内容", forType: .string)
        await WriteBack.waitForPendingPaste(on: pasteboard)
        XCTAssertFalse(snapshot.restoreIfUnchanged(expected: temporary, to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "用户刚复制的内容")
    }

    func testRestoredScreenshotRetainsIdentityButExternalCopyDoesNot() throws {
        defer { ClipboardImageProvenance.reset() }
        pasteboard.clearContents()
        pasteboard.setData(Data([0, 1, 2]), forType: .png)
        ClipboardImageProvenance.noteWrite(to: pasteboard, label: "截图")
        let ticket = try XCTUnwrap(ClipboardImageProvenance.ticket(on: pasteboard))
        let snapshot = ClipboardSnapshot(pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("划词", forType: .string)
        XCTAssertTrue(snapshot.restoreIfUnchanged(expected: pasteboard.changeCount, to: pasteboard))
        XCTAssertEqual(ClipboardImageProvenance.ticket(on: pasteboard), ticket)
        pasteboard.clearContents()
        pasteboard.setData(Data([0, 1, 2]), forType: .png)
        XCTAssertNil(ClipboardImageProvenance.ticket(on: pasteboard))
    }

    // MARK: - 辅助

    private func environment(
        isAccessibilityTrusted: @escaping () -> Bool = { true },
        isSecureInputEnabled: @escaping () -> Bool = { false },
        paste: @escaping () -> Void = {},
        clipboardRestoreDelay: TimeInterval = 0.05
    ) -> WriteBack.Environment {
        WriteBack.Environment(
            isAccessibilityTrusted: isAccessibilityTrusted,
            isSecureInputEnabled: isSecureInputEnabled,
            frontmost: { [target] in target },
            activate: { _ in },
            paste: paste,
            hasInsertionPoint: { _ in true },
            settleDelay: 0,
            clipboardRestoreDelay: clipboardRestoreDelay
        )
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        timeout: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("等待条件超时", file: file, line: line)
    }
}
