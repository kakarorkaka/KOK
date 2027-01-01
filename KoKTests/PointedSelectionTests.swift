import AppKit
import XCTest

@MainActor
final class PointedSelectionTests: XCTestCase {
    private let mouse = PointedSelection.Click(pid: 2, windowID: 12, point: CGPoint(x: 125, y: 110),
                                              right: false, time: 20, hover: true)
    private let right = PointedSelection.Click(pid: 2, windowID: 12, point: CGPoint(x: 415, y: 310),
                                              right: true, time: 20)
    private let area = CGRect(x: 30, y: 40, width: 200, height: 160)

    private func sample() throws -> Data {
        let rep = NSBitmapImageRep(cgImage: try ActionImage.sample(.readText))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testHoverLocksPointerShowsCorrectSourceAndRequiresReview() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let selections = PointedSelection(copies: RecentImageCopy(board: board))
        let request = PointedSelection.Request(version: board.changeCount, revision: 0, click: nil, pointer: mouse, dragged: false)
        let image = try ActionReference(data: sample())
        let capture = await selections.resolveTargets(request, valid: { true }) { target in
            XCTAssertEqual(target, self.mouse)
            return .init(image: image.attachment, actionReference: image, screenRect: self.area)
        }
        XCTAssertEqual(capture?.label, "悬停图片")
        XCTAssertEqual(capture?.screenRect, area)
        XCTAssertEqual(capture?.image, image.attachment)
        XCTAssertEqual(capture?.actionReference, image)
        XCTAssertTrue(capture?.needsImageReview == true)
        XCTAssertNotNil(capture?.questionHint)
    }

    func testRightClickLocksOriginalPointEvenOverAnotherImageAndDoesNotCopyOnMiss() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let selections = PointedSelection(copies: RecentImageCopy(board: board))
        let request = PointedSelection.Request(version: board.changeCount, revision: 0, click: right, pointer: mouse, dragged: false)
        let image = try ActionReference(data: sample())
        XCTAssertEqual(request.targets, [right])
        let capture = await selections.resolveTargets(request, valid: { true }) { target in
            XCTAssertEqual(target.point, self.right.point)
            return .init(image: image.attachment)
        }
        XCTAssertEqual(capture?.label, "右键图片")
        XCTAssertTrue(capture?.needsImageReview == true)
        let miss = await selections.resolveTargets(request, valid: { true }) { _ in nil }
        XCTAssertEqual(miss?.failure, .rightClickMiss)
        XCTAssertEqual(board.changeCount, request.version)
    }

    private func picture(_ color: NSColor) throws -> ActionReference {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 100,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        context.cgContext.setFillColor(color.cgColor)
        context.cgContext.fill(CGRect(x: 0, y: 0, width: 120, height: 100))
        return try ActionReference(data: XCTUnwrap(rep.representation(using: .png, properties: [:])))
    }

    func testThreeViewerPagesAtSamePointAlwaysUseFreshPixels() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let selections = PointedSelection(copies: RecentImageCopy(board: board))
        selections.noteActivation(pid: mouse.pid)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ChatViewModel(resultStore: ResultStore(directory: directory),
                                  conversationStore: ConversationStore(directory: directory.appendingPathComponent("chat")),
                                  voice: VoiceFlowTests.FakeVoice())
        model.pasteboard = board
        var reads = 0
        let pages = try [picture(.red), picture(.green), picture(.blue)]
        XCTAssertNotEqual(pages[0].attachment, pages[1].attachment)
        XCTAssertNotEqual(pages[1].attachment, pages[2].attachment)
        for page in pages {
            let request = PointedSelection.Request(version: board.changeCount, revision: selections.revision,
                click: nil, pointer: mouse, dragged: false, motion: selections.motion)
            model.startShortcutSelection {
                await selections.resolveTargets(request, valid: { selections.revision == request.revision }) { target in
                    reads += 1
                    XCTAssertEqual(target, self.mouse)
                    selections.noteActivation(pid: self.mouse.pid)
                    selections.noteScroll(dx: 0, dy: 0)
                    return .init(image: page.attachment, actionReference: page, screenRect: self.area)
                } ?? .init()
            }
            XCTAssertNil(model.context)
            await model.finishShortcutTap()
            XCTAssertEqual(model.context?.image, page.attachment)
            XCTAssertEqual(model.context?.screenRect, area)
            XCTAssertNil(model.context?.actionReference)
            XCTAssertNotNil(model.selectionHint)
        }
        XCTAssertEqual(reads, 3)
        XCTAssertTrue(model.messages.isEmpty)
    }

    func testMotionDuringHoverDropsOldFrameAndRetriesOnce() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let selections = PointedSelection(copies: RecentImageCopy(board: board))
        let old = try picture(.red)
        let next = try picture(.blue)
        let earlier = PointedSelection.Click(pid: right.pid, windowID: right.windowID, point: right.point,
                                             right: false, time: 20)
        selections.record(earlier, on: board)
        let request = PointedSelection.Request(version: board.changeCount, revision: selections.revision,
            click: earlier, pointer: mouse, dragged: false)
        XCTAssertEqual(request.targets, [mouse])
        var reads = 0
        let result = await selections.resolveTargets(request, valid: { selections.revision == request.revision }) { target in
            XCTAssertEqual(target, self.mouse)
            reads += 1
            if reads == 1 {
                selections.noteScroll(dx: 1, dy: 0)
                return .init(image: old.attachment)
            }
            return .init(image: next.attachment)
        }
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(result?.image, next.attachment)
        XCTAssertNil(selections.click(for: 2, on: board, now: 21))
        reads = 0
        let moving = await selections.resolveTargets(request, valid: { true }) { _ in
            reads += 1
            selections.noteScroll(dx: 0, dy: 2)
            return .init(image: old.attachment)
        }
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(moving?.failure, .movingImage)
        XCTAssertNil(moving?.image)
    }

    func testTemporaryViewerGapReloadsButScrolledRightClickDoesNotGuess() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let selections = PointedSelection(copies: RecentImageCopy(board: board))
        let image = try picture(.green)
        let request = PointedSelection.Request(version: board.changeCount, revision: 0,
            click: nil, pointer: mouse, dragged: false)
        var reads = 0
        let recovered = await selections.resolveTargets(request, valid: { true }) { _ in
            reads += 1
            return reads == 1 ? nil : .init(image: image.attachment)
        }
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(recovered?.image, image.attachment)
        selections.record(right, on: board)
        let menu = PointedSelection.Request(version: board.changeCount, revision: selections.revision,
            click: right, pointer: mouse, dragged: false)
        reads = 0
        let moved = await selections.resolveTargets(menu, valid: { true }) { _ in
            reads += 1
            selections.noteScroll(dx: 0, dy: 1)
            return .init(image: image.attachment)
        }
        XCTAssertNil(moved?.image)
        XCTAssertEqual(moved?.failure, .movingImage)
        XCTAssertEqual(reads, 1)
        XCTAssertNil(selections.click(for: 2, on: board, now: 21))
    }

    func testOnePressRecoversFromLateBrowserAndDiscardedFirstBitmap() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let selections = PointedSelection(copies: RecentImageCopy(board: board))
        let request = PointedSelection.Request(version: board.changeCount, revision: 0,
                                               click: nil, pointer: mouse, dragged: false)
        let page = try picture(.blue)
        var reads = 0
        let capture = await selections.resolveTargets(request, valid: { true }) { target in
            XCTAssertEqual(target, self.mouse)
            reads += 1
            switch reads {
            case 1, 2: return nil
            case 3: return .init(failure: .unreadableImage)
            default: return .init(image: page.attachment, screenRect: self.area)
            }
        }
        XCTAssertEqual(reads, 4)
        XCTAssertEqual(capture?.image, page.attachment)
        XCTAssertEqual(capture?.needsImageReview, true)
        XCTAssertEqual(capture?.screenRect, area)
        XCTAssertEqual(board.changeCount, request.version)
    }

    func testConfirmedButUnstableImageCannotBecomeAnEmptyQuestion() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let selections = PointedSelection(copies: RecentImageCopy(board: board))
        let request = PointedSelection.Request(version: board.changeCount, revision: 0,
                                               click: nil, pointer: mouse, dragged: false)
        var reads = 0
        let miss = await selections.resolveTargets(request, valid: { true }) { _ in
            reads += 1
            return reads == 1 ? .init(failure: .unreadableImage) : nil
        }
        XCTAssertEqual(miss?.failure, .unreadableImage)
        XCTAssertNotNil(miss?.questionHint)
        XCTAssertLessThanOrEqual(reads, 4)
        reads = 0
        let denied = await selections.resolveTargets(request, valid: { true }) { _ in
            reads += 1
            return .init(failure: .screenPermission)
        }
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(denied?.failure, .screenPermission)
    }

    func testInterruptedRetryDoesNotReadAgainOrUseOldPixels() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let selections = PointedSelection(copies: RecentImageCopy(board: board))
        let request = PointedSelection.Request(version: board.changeCount, revision: 0,
                                               click: nil, pointer: mouse, dragged: false)
        var reads = 0
        let pending = Task { @MainActor in
            await selections.resolveTargets(request, valid: { true }) { _ in
                reads += 1
                return nil
            }
        }
        while reads == 0 { await Task.yield() }
        pending.cancel()
        let cancelled = await pending.value
        XCTAssertEqual(cancelled?.failure, .focusChanged)
        XCTAssertEqual(reads, 1)
        reads = 0
        let changed = await selections.resolveTargets(request, valid: { true }) { _ in
            reads += 1
            if reads == 2 { board.clearContents() }
            return nil
        }
        XCTAssertEqual(changed?.failure, .clipboardChanged)
        XCTAssertEqual(reads, 2)
    }

    func testViewerPublishesMetadataThenBitmapAcrossChangesInOnePress() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let image = try picture(.blue)
        board.clearContents()
        board.setString("原来的内容", forType: .string)
        let snapshot = ClipboardSnapshot(board)
        board.clearContents()
        board.setData(Data([1]), forType: .init("test.viewer.metadata"))
        let first = board.changeCount
        let writer = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(30))
            board.clearContents()
            board.setData(Data(), forType: .png)
            try await Task.sleep(for: .milliseconds(70))
            board.clearContents()
            let item = NSPasteboardItem()
            item.setString("file:///do-not-open.png", forType: .fileURL)
            item.setData(image.data, forType: .png)
            XCTAssertTrue(board.writeObjects([item]))
        }
        let result = await SelectionProvider.readActionCopy(on: board, firstVersion: first,
            deadline: Date().addingTimeInterval(0.5), valid: { true })
        try await writer.value
        XCTAssertNil(result.failure)
        XCTAssertEqual(result.image, image.attachment)
        XCTAssertNil(result.text)
        XCTAssertTrue(result.needsImageReview)
        XCTAssertEqual(result.copyVersion, board.changeCount)
        XCTAssertFalse(snapshot.restoreIfUnchanged(expected: first, to: board))
        XCTAssertEqual(board.data(forType: .png), image.data)
    }

    func testViewerFinishesLargeImageAfterInitialEmptyPeriod() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bytes = try picture(.green).data
        board.clearContents()
        let first = board.changeCount
        let writer = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(195))
            board.clearContents()
            board.setData(bytes, forType: .png)
        }
        let result = await SelectionProvider.readActionCopy(on: board, firstVersion: first,
            deadline: Date().addingTimeInterval(0.45), valid: { true })
        try await writer.value
        XCTAssertEqual(result.actionReference?.data, bytes)
        XCTAssertTrue(result.needsImageReview)
        XCTAssertEqual(result.copyVersion, board.changeCount)
    }

    func testViewerImageReplacedByUserTextBeforeSettlingIsNeverAttachedOrRestored() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let snapshot = ClipboardSnapshot(board)
        board.clearContents()
        board.setData(try picture(.red).data, forType: .png)
        let first = board.changeCount
        // Inject the replacement at the first recheck after polling begins.
        // An independently scheduled timer can run after the reader on a busy CI host.
        var checks = 0
        let result = await SelectionProvider.readActionCopy(on: board, firstVersion: first,
            deadline: Date().addingTimeInterval(0.5), valid: {
                checks += 1
                if checks == 2 {
                    board.clearContents()
                    XCTAssertTrue(board.setString("新的文字", forType: .string))
                }
                return true
            })
        XCTAssertGreaterThanOrEqual(checks, 2)
        XCTAssertTrue(result.isEmpty)
        XCTAssertEqual(result.failure, .clipboardChanged)
        XCTAssertFalse(snapshot.restoreIfUnchanged(expected: first, to: board))
        XCTAssertEqual(board.string(forType: .string), "新的文字")
    }

    func testViewerSingleWriteRestoresOldPasteboardAndCannotReattachIt() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let old = try picture(.red)
        let current = try picture(.green)
        board.setData(old.data, forType: .png)
        let copies = RecentImageCopy(board: board)
        let snapshot = ClipboardSnapshot(board)
        board.clearContents()
        board.setData(current.data, forType: .png)
        let result = await SelectionProvider.finishActionCopy(using: copies, snapshot: snapshot,
            firstVersion: board.changeCount, deadline: Date().addingTimeInterval(0.45), valid: { true })
        XCTAssertEqual(result.image, current.attachment)
        XCTAssertNil(result.copyVersion)
        XCTAssertEqual(board.data(forType: .png), old.data)
        XCTAssertNil(copies.take())
    }

    func testViewerThreeMultiWritePagesAttachOnceEachWithoutSecondPress() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let copies = RecentImageCopy(board: board)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = ChatViewModel(resultStore: ResultStore(directory: directory),
                                  conversationStore: ConversationStore(directory: directory.appendingPathComponent("chat")),
                                  voice: VoiceFlowTests.FakeVoice())
        model.pasteboard = board
        model.input = "请描述这张图"
        var reads = 0
        for current in try [picture(.red), picture(.blue), picture(.green)] {
            XCTAssertNil(copies.take())
            let snapshot = ClipboardSnapshot(board)
            board.clearContents()
            board.setData(Data([0]), forType: .init("test.viewer.format"))
            let first = board.changeCount
            model.startShortcutSelection {
                reads += 1
                return await SelectionProvider.finishActionCopy(using: copies, snapshot: snapshot,
                    firstVersion: first, deadline: Date().addingTimeInterval(0.42), valid: { true })
            }
            try await Task.sleep(for: .milliseconds(25))
            board.clearContents()
            board.setData(current.data, forType: .png)
            await model.finishShortcutTap()
            XCTAssertEqual(model.context?.image, current.attachment)
            XCTAssertEqual(model.context?.copyVersion, board.changeCount)
            XCTAssertEqual(model.context?.needsImageReview, true)
            XCTAssertEqual(model.selectionHint, "请核对图片后发送。")
            XCTAssertEqual(model.input, "请描述这张图")
            XCTAssertTrue(model.messages.isEmpty)
            XCTAssertNil(copies.take())
        }
        XCTAssertEqual(reads, 3)
    }

    func testViewerDoesNotRecoverPrivateMultipleOrUnfocusedChanges() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let copies = RecentImageCopy(board: board)
        let bytes = try picture(.red).data
        for variant in 0...2 {
            let snapshot = ClipboardSnapshot(board)
            board.clearContents()
            let first = board.changeCount
            let item = NSPasteboardItem()
            item.setData(bytes, forType: .png)
            let extra = NSPasteboardItem()
            extra.setData(bytes, forType: .png)
            if variant == 0 { item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")) }
            board.clearContents()
            XCTAssertTrue(board.writeObjects(variant == 1 ? [item, extra] : [item]))
            let stamp = board.changeCount
            let result = await SelectionProvider.finishActionCopy(using: copies, snapshot: snapshot,
                firstVersion: first, deadline: Date().addingTimeInterval(0.42), valid: { variant != 2 })
            XCTAssertTrue(result.isEmpty)
            XCTAssertNotNil(result.failure)
            XCTAssertEqual(board.changeCount, stamp)
        }
    }

    func testActionCopyWaitsForBitmapAndDoesNotRestoreAcrossVersions() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bytes = try sample()
        board.setString("原剪贴板", forType: .string)
        let snapshot = ClipboardSnapshot(board)
        board.clearContents()
        let first = board.changeCount
        let writer = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(25))
            board.clearContents()
            let item = NSPasteboardItem()
            item.setString("file:///unrelated.png", forType: .fileURL)
            item.setData(bytes, forType: .png)
            XCTAssertTrue(board.writeObjects([item]))
        }
        let captured = await SelectionProvider.readActionCopy(on: board, firstVersion: first,
            deadline: Date().addingTimeInterval(0.5), valid: { true })
        try await writer.value
        XCTAssertEqual(captured.actionReference?.data, bytes)
        XCTAssertNil(captured.text)
        XCTAssertTrue(captured.needsImageReview)
        XCTAssertEqual(captured.copyVersion, board.changeCount)
        XCTAssertFalse(snapshot.restoreIfUnchanged(expected: first, to: board))
        XCTAssertEqual(board.data(forType: .png), bytes)
    }

    func testActionCopyRejectsLaterTextPrivateBitmapAndFocusChange() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bytes = try sample()
        let snapshot = ClipboardSnapshot(board)
        board.clearContents()
        let first = board.changeCount
        let writer = Task { @MainActor in
            board.clearContents()
            board.setString("用户后来复制的内容", forType: .string)
        }
        let later = await SelectionProvider.readActionCopy(on: board, firstVersion: first,
            deadline: Date().addingTimeInterval(0.5), valid: { true })
        await writer.value
        XCTAssertEqual(later.failure, .clipboardChanged)
        XCTAssertNil(later.text)
        XCTAssertFalse(snapshot.restoreIfUnchanged(expected: first, to: board))
        XCTAssertEqual(board.string(forType: .string), "用户后来复制的内容")
        board.clearContents()
        board.setData(bytes, forType: .png)
        board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        let hidden = await SelectionProvider.readActionCopy(on: board, firstVersion: board.changeCount,
            deadline: Date().addingTimeInterval(0.5), valid: { true })
        XCTAssertTrue(hidden.isEmpty)
        XCTAssertEqual(hidden.failure, .unsupported)
        let switched = await SelectionProvider.readActionCopy(on: board, firstVersion: board.changeCount,
            deadline: Date().addingTimeInterval(0.5), valid: { false })
        XCTAssertTrue(switched.isEmpty)
        XCTAssertEqual(switched.failure, .focusChanged)
    }

    func testSwitchOrClipboardChangeInvalidatesAnInflightHit() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let selections = PointedSelection(copies: RecentImageCopy(board: board))
        let request = PointedSelection.Request(version: board.changeCount, revision: 0, click: nil, pointer: mouse, dragged: false)
        let image = try ActionReference(data: sample())
        let moved = await selections.resolveTargets(request, valid: { selections.revision == request.revision }) { _ in
            selections.noteActivation(pid: 3)
            return .init(image: image.attachment)
        }
        XCTAssertEqual(moved?.failure, .focusChanged)
        XCTAssertNil(moved?.image)
        let changed = await selections.resolveTargets(request, valid: { true }) { _ in
            board.clearContents()
            board.setString("另一项", forType: .string)
            return .init(image: image.attachment)
        }
        XCTAssertEqual(changed?.failure, .clipboardChanged)
        XCTAssertNil(changed?.image)
    }

    func testNewCopyWinsOverOlderRightClickAndHoverWithoutManualPaste() async throws {
        let board = NSPasteboard.withUniqueName()
        let copies = RecentImageCopy(board: board)
        let selections = PointedSelection(copies: copies)
        defer { selections.clear(); board.releaseGlobally() }
        selections.record(right, on: board)
        let bytes = try sample()
        board.clearContents()
        board.setData(bytes, forType: .png)
        let request = PointedSelection.Request(version: board.changeCount, revision: selections.revision,
            click: selections.click(for: 2, on: board, now: 21), pointer: mouse, dragged: false)
        XCTAssertNil(request.click)
        let capture = await selections.prepared(for: request)
        XCTAssertEqual(capture?.actionReference?.data, bytes)
        XCTAssertEqual(capture?.label, "复制的图片")
        XCTAssertNil(capture?.questionHint)
        XCTAssertNil(selections.takePreparedImage())
    }

    func testExternalScreenshotClearedBeforeTriggerAndPublishedAfterDrag() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let copies = RecentImageCopy(board: board)
        let selections = PointedSelection(copies: copies)
        let bytes = try sample()
        board.clearContents()
        let request = PointedSelection.Request(version: board.changeCount, revision: selections.revision,
            click: nil, pointer: mouse, dragged: true)
        let writer = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(55))
            board.setData(bytes, forType: .png)
        }
        let ready = await selections.prepared(for: request)
        try await writer.value
        XCTAssertEqual(ready?.actionReference?.data, bytes)
        XCTAssertEqual(ready?.needsImageReview, true)
        XCTAssertEqual(board.data(forType: .png), bytes)
        XCTAssertNil(selections.takePreparedImage())
        XCTAssertFalse(copies.mayBeWritingBitmap())
    }

    func testPendingExternalScreenshotNeverReadsAReplacementTextOrPrivateData() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let selections = PointedSelection(copies: RecentImageCopy(board: board))
        let bytes = try sample()
        for concealed in [false, true] {
            board.clearContents()
            let request = PointedSelection.Request(version: board.changeCount, revision: selections.revision,
                click: nil, pointer: mouse, dragged: true)
            let writer = Task { @MainActor in
                try await Task.sleep(for: .milliseconds(15))
                board.clearContents()
                if concealed {
                    board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
                    board.setData(bytes, forType: .png)
                } else { board.setString("替代文字", forType: .string) }
            }
            let result = await selections.prepared(for: request)
            try await writer.value
            XCTAssertNil(result?.image)
            XCTAssertNil(result?.text)
            XCTAssertEqual(result?.failure, .clipboardChanged)
        }
    }

    func testLateCopyStillEmptyAtFirstCheckFinishesBeforeAnyCopyCommand() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let selections = PointedSelection(copies: RecentImageCopy(board: board))
        let bytes = try picture(.green).data
        let request = PointedSelection.Request(version: board.changeCount, revision: 0, click: nil, pointer: mouse, dragged: false)
        board.clearContents()
        let writer = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(150))
            board.clearContents()
            board.setData(bytes, forType: .png)
        }
        let result = await selections.prepared(for: request)
        try await writer.value
        XCTAssertEqual(result?.actionReference?.data, bytes)
        XCTAssertEqual(result?.needsImageReview, true)
        XCTAssertNil(selections.takePreparedImage())
    }

    func testDelayedCopyIsAdoptedWithoutReadingAnEarlierImageOrSimulatedCopy() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let selections = PointedSelection(copies: RecentImageCopy(board: board))
        let bytes = try sample()
        let request = PointedSelection.Request(version: board.changeCount, revision: 0, click: nil, pointer: mouse, dragged: false)
        let lookup = Task { await selections.prepared(for: request) }
        await Task.yield()
        board.clearContents()
        board.setData(bytes, forType: .png)
        let captured = await lookup.value
        XCTAssertEqual(captured?.actionReference?.data, bytes)
        XCTAssertTrue(captured?.needsImageReview == true)
        XCTAssertEqual(captured?.copyVersion, board.changeCount)
        XCTAssertNil(selections.takePreparedImage())
    }

    func testOnlyRightClickCanProbeAroundCoverAndMustContainOriginalPoint() async throws {
        let window = CGRect(x: 0, y: 0, width: 620, height: 420)
        let center = CGPoint(x: area.midX, y: area.midY)
        let cover = CGRect(x: center.x - 40, y: center.y - 90, width: 200, height: 180)
        func hit(_ p: CGPoint) -> CGRect? { area.contains(p) && !cover.contains(p) ? area : nil }
        XCTAssertNil(ImageHit.search(at: center, right: false, window: window, query: hit))
        XCTAssertEqual(ImageHit.search(at: center, right: true, window: window, query: hit)?.rect, area)
        let outside = CGPoint(x: area.maxX + 5, y: area.midY)
        XCTAssertNil(ImageHit.search(at: outside, right: true, window: window) { self.area.contains($0) ? self.area : nil })
        XCTAssertNil(ImageHit.search(at: center, right: true, window: window) { p in
            guard p != center else { return nil }
            return p.x > center.x ? self.area : self.area.insetBy(dx: 5, dy: 5)
        })
    }
}
