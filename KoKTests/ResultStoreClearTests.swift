//
//  ResultStoreClearTests.swift
//  KoKTests
//
//  清空历史：记录先从列表拿掉，图片文件要等撤销窗口结束才真删。
//  测试全部指向临时目录，不会碰到用户真实的结果历史。
//

import XCTest

@MainActor
final class ResultStoreClearTests: XCTestCase {

    private var tempDirectory: URL!
    private var store: ResultStore!

    override func setUp() async throws {
        try await super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-results-\(UUID().uuidString)", isDirectory: true)
        store = ResultStore(directory: tempDirectory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDirectory)
        try await super.tearDown()
    }

    private func makeRecord(_ text: String, imageFile: String? = nil) -> ResultStore.Record {
        ResultStore.Record(
            id: UUID(),
            kind: imageFile == nil ? .translate : .image,
            sourceText: text,
            outputText: "译文：\(text)",
            engineName: "测试引擎",
            timestamp: Date(),
            imageFile: imageFile
        )
    }

    // MARK: - 清空后可撤销

    func testClearStagesRecordsAndUndoRestoresThem() {
        store.add(makeRecord("第一条"))
        store.add(makeRecord("第二条"))
        XCTAssertEqual(store.records.count, 2)

        store.clear()
        XCTAssertTrue(store.records.isEmpty, "清空后列表应当立刻为空")
        XCTAssertTrue(store.canUndoClear)
        XCTAssertEqual(store.pendingClearCount, 2)

        store.undoClear()
        XCTAssertEqual(store.records.count, 2, "撤销后记录应当回来")
        XCTAssertFalse(store.canUndoClear)
    }

    // MARK: - 图片文件要等窗口结束才真删

    func testImageFilesSurviveUntilTheUndoWindowEnds() async throws {
        let fileName = "test-image.png"
        let fileURL = store.imagesDirectory.appendingPathComponent(fileName)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: fileURL)
        store.add(makeRecord("一张图", imageFile: fileName))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        store.clear()
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: fileURL.path),
            "撤销窗口内图片文件不能删，否则就撤销不回来了"
        )

        try await Task.sleep(nanoseconds: UInt64((ResultStore.undoWindowSeconds + 0.4) * 1_000_000_000))

        XCTAssertFalse(store.canUndoClear, "窗口结束后不能再撤销")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fileURL.path),
            "窗口结束后图片文件才真正删除"
        )
    }

    // MARK: - 撤销窗口内新增的记录排在前面

    func testUndoKeepsRecordsAddedDuringTheWindow() {
        let old = makeRecord("旧的")
        store.add(old)
        store.clear()

        let new = makeRecord("窗口内新增的")
        store.add(new)

        store.undoClear()
        XCTAssertEqual(store.records.count, 2)
        XCTAssertEqual(store.records.first?.id, new.id, "新增的记录更新，应当排在前面")
        XCTAssertEqual(store.records.last?.id, old.id)
    }

    // MARK: - 窗口内删除待撤销的记录

    func testDeletingAStagedRecordRemovesItImmediately() throws {
        let fileName = "staged.png"
        let fileURL = store.imagesDirectory.appendingPathComponent(fileName)
        try Data([0x01]).write(to: fileURL)
        let record = makeRecord("待撤销的图", imageFile: fileName)
        store.add(record)

        store.clear()
        XCTAssertEqual(store.pendingClearCount, 1)

        store.delete(record.id)
        XCTAssertEqual(store.pendingClearCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path), "明确删除的那条应当立刻删图")
    }

    // MARK: - 退出 App 时直接落地（applicationWillTerminate 走的那条链）

    func testFinalizingOnTerminationDeletesStagedImages() throws {
        let fileName = "terminate.png"
        let fileURL = store.imagesDirectory.appendingPathComponent(fileName)
        try Data([0x02]).write(to: fileURL)
        store.add(makeRecord("退出前清空的图", imageFile: fileName))

        store.clear()
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        store.finalizePendingClear()

        XCTAssertFalse(store.canUndoClear, "落地之后不能再撤销")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fileURL.path),
            "退出时必须把待撤销的图片删掉，否则永久残留"
        )
    }

    // MARK: - 空历史不进入撤销窗口

    func testClearingAnEmptyHistoryDoesNothing() {
        store.clear()
        XCTAssertFalse(store.canUndoClear)
        XCTAssertEqual(store.pendingClearCount, 0)
    }
}
