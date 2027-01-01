import AppKit
import XCTest

@MainActor
final class RecentImageCopyTests: XCTestCase {
    private func sample() throws -> Data {
        let bitmap = NSBitmapImageRep(cgImage: try ActionImage.sample(.readText))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testNoOldClipboardAndImmediateCopyAdoptedOnce() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bytes = try sample()
        board.setData(bytes, forType: .png)
        let recent = RecentImageCopy(board: board, now: 50)
        XCTAssertNil(recent.take(now: 50.1))
        let item = NSPasteboardItem()
        item.setData(bytes, forType: .png)
        item.setString("https://example.invalid/private", forType: .string)
        item.setString("https://example.invalid/private", forType: .URL)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item]))
        let before = board.changeCount
        let result = try XCTUnwrap(recent.take(now: 50.15))
        XCTAssertEqual(result.label, "复制的图片")
        XCTAssertEqual(result.image, ImageEncoder.encode(data: bytes))
        XCTAssertEqual(result.actionReference?.data, bytes)
        XCTAssertEqual(result.copyVersion, before)
        XCTAssertNil(result.text)
        XCTAssertEqual(before, board.changeCount)
        XCTAssertEqual(board.string(forType: .string), "https://example.invalid/private")
        XCTAssertNil(recent.take(now: 51))
    }

    func testRealBitmapWinsOverAuxiliaryFileAddressAndLinkAloneCannotReviveClickOrScreenshot() async throws {
        let board = NSPasteboard.withUniqueName()
        let pending = PointedSelection()
        defer { board.releaseGlobally(); pending.clear() }
        let recent = RecentImageCopy(board: board, now: 1)
        let bytes = try sample()
        let item = NSPasteboardItem()
        item.setData(bytes, forType: .png)
        item.setString("file:///never-open-this.png", forType: .fileURL)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item]))
        XCTAssertEqual(recent.take(now: 1.2)?.actionReference?.data, bytes)
        pending.record(.init(pid: 1, windowID: 1, point: .zero, right: true, time: 1), on: board)
        board.clearContents()
        board.setString("https://example.invalid/one.png", forType: .URL)
        XCTAssertNil(recent.take(now: 1.3))
        XCTAssertNil(pending.click(for: 1, on: board, now: 1.3))
        pending.recordScreenshot(data: bytes, on: board, now: 1.4)
        board.clearContents()
        board.setString("https://example.invalid/two.png", forType: .string)
        XCTAssertNil(recent.take(now: 1.5))
        XCTAssertNil(pending.consumeScreenshot(on: board, now: 1.5))
    }

    func testOlderCopyAndObservationGapRequireReviewWhileExplicitDiscardPreventsReuse() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bytes = try sample()
        let recent = RecentImageCopy(board: board, now: 0)
        board.clearContents()
        board.setData(bytes, forType: .png)
        for t in 1...16 { recent.observe(now: Double(t)) }
        let delayed = try XCTUnwrap(recent.take(now: 16.1))
        XCTAssertEqual(delayed.actionReference?.data, bytes)
        XCTAssertTrue(delayed.needsImageReview)
        XCTAssertNotNil(delayed.questionHint)
        XCTAssertNil(recent.take(now: 16.2))
        board.clearContents()
        board.setData(bytes, forType: .png)
        recent.discard(now: 16.5)
        XCTAssertNil(recent.take(now: 17))
        board.clearContents()
        board.setData(bytes, forType: .png)
        let afterGap = try XCTUnwrap(recent.take(now: 80))
        XCTAssertTrue(afterGap.needsImageReview)
        XCTAssertEqual(afterGap.actionReference?.data, bytes)
    }

    func testClipboardReplacementAndPrivateOrInvalidTypesCannotResurrectImages() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let recent = RecentImageCopy(board: board, now: 0)
        let data = try sample()
        board.clearContents()
        board.setData(data, forType: .png)
        recent.observe(now: 0.5)
        board.clearContents()
        board.setString("https://example.invalid/picture.png", forType: .URL)
        XCTAssertNil(recent.take(now: 0.6))
        board.clearContents()
        board.setData(data, forType: .png)
        board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        XCTAssertNil(recent.take(now: 0.8))
        board.clearContents()
        board.setData(Data("link".utf8), forType: .png)
        XCTAssertEqual(recent.take(now: 1)?.failure, .invalidCopy)
        board.clearContents()
        let items = [NSPasteboardItem(), NSPasteboardItem()]
        for item in items { item.setData(data, forType: .png) }
        XCTAssertTrue(board.writeObjects(items))
        XCTAssertEqual(recent.take(now: 1.5)?.failure, .multipleImages)
    }

    func testClickOrAppSwitchStillPreviewsOnceAndBadFirstRepresentationFallsBack() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let recent = RecentImageCopy(board: board, now: 0)
        let data = try sample()
        let item = NSPasteboardItem()
        item.setData(Data([1, 2]), forType: .png)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        item.setData(try XCTUnwrap(rep.tiffRepresentation), forType: .tiff)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item]))
        recent.requireReview(now: 0.01)
        recent.requireReview(now: 0.2)
        let capture = try XCTUnwrap(recent.take(now: 0.3))
        XCTAssertNotNil(capture.image)
        XCTAssertTrue(capture.needsImageReview)
        XCTAssertNil(recent.take(now: 0.4))
        board.clearContents()
        board.setData(data, forType: .png)
        XCTAssertEqual(recent.take(now: 0.5)?.needsImageReview, false)
    }

    func testScreenshotIsNotAdoptedTwice() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); ClipboardImageProvenance.reset() }
        let recent = RecentImageCopy(board: board, now: 1)
        let pointed = PointedSelection(copies: recent)
        board.clearContents()
        board.setData(try sample(), forType: .png)
        ClipboardImageProvenance.noteWrite(to: board, label: "截图", isScreenshot: true)
        pointed.recordScreenshot(ticket: try XCTUnwrap(ClipboardImageProvenance.ticket(on: board)), on: board, now: 1.2)
        let shot = try XCTUnwrap(pointed.takePreparedImage())
        XCTAssertEqual(shot.label, "截图")
        XCTAssertNotNil(shot.image)
        XCTAssertNil(pointed.takePreparedImage())
        XCTAssertNil(pointed.consumeScreenshot(on: board, now: 1.5))
        XCTAssertNil(recent.take(now: 1.6))
    }

    func testExplicitPasteWorksAfterExpiryAndDoesNotSwallowText() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setData(try sample(), forType: .png)
        let model = ChatViewModel()
        model.pasteboard = board
        model.input = "会议时间"
        XCTAssertTrue(model.pasteQuestionImage())
        XCTAssertEqual(model.context?.label, "粘贴的图片")
        XCTAssertEqual(model.input, "会议时间")
        XCTAssertFalse(model.isStreaming)
        model.removeContextImage()
        XCTAssertNil(model.context)
        board.clearContents()
        board.setString("纯文字", forType: .string)
        XCTAssertFalse(model.pasteQuestionImage())
    }
}
