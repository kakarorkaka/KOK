//
//  ClipboardSnapshotTests.swift
//  KoKTests
//
//  截图前的剪贴板快照：只有剪贴板还停在我们写进去的那一版时才恢复，
//  否则会把用户之后复制的东西冲掉。
//
//  测试用独立的命名剪贴板，不碰用户真正在用的通用剪贴板。
//

import XCTest
import AppKit

@MainActor
final class ClipboardSnapshotTests: XCTestCase {

    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("KoKTests-\(UUID().uuidString)"))
    }

    func testSnapshotRestoresTheOriginalContent() {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()
        pasteboard.setString("用户原来复制的内容", forType: .string)

        let snapshot = ClipboardSnapshot(pasteboard)

        // 模拟截图：直接覆盖剪贴板
        pasteboard.clearContents()
        pasteboard.setString("截图内容", forType: .string)
        let afterScreenshot = pasteboard.changeCount

        XCTAssertTrue(snapshot.restoreIfUnchanged(expected: afterScreenshot, to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "用户原来复制的内容")
    }

    func testRestoreIsSkippedWhenTheUserCopiedSomethingElse() {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()
        pasteboard.setString("用户原来复制的内容", forType: .string)

        let snapshot = ClipboardSnapshot(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString("截图内容", forType: .string)
        let afterScreenshot = pasteboard.changeCount

        // 用户之后又复制了别的东西
        pasteboard.clearContents()
        pasteboard.setString("用户后来复制的内容", forType: .string)

        XCTAssertFalse(
            snapshot.restoreIfUnchanged(expected: afterScreenshot, to: pasteboard),
            "剪贴板已经变了就不该恢复，否则会冲掉用户后来的内容"
        )
        XCTAssertEqual(pasteboard.string(forType: .string), "用户后来复制的内容")
    }

    func testSnapshotOfAnEmptyPasteboardRestoresToEmpty() {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()

        let snapshot = ClipboardSnapshot(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString("截图内容", forType: .string)
        let afterScreenshot = pasteboard.changeCount

        XCTAssertTrue(snapshot.restoreIfUnchanged(expected: afterScreenshot, to: pasteboard))
        XCTAssertNil(pasteboard.string(forType: .string))
    }
}
