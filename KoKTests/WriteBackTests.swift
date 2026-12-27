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
            activationTimeout: 1,
            activationPollInterval: 0.01,
            settleDelay: 0,
            clipboardRestoreDelay: 0.05
        )

        let outcome = await WriteBack.write("文字", into: target, pasteboard: pasteboard, environment: environment)

        XCTAssertEqual(outcome, .written)
        XCTAssertEqual(activated, 1, "目标不在前台时应该激活它")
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
