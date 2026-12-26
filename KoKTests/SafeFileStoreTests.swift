//
//  SafeFileStoreTests.swift
//  KoKTests
//
//  本机数据文件：原子写、保留上一版备份、损坏自动恢复。
//

import XCTest

final class SafeFileStoreTests: XCTestCase {

    /// Swift 6.3 的 isolated deinit 在 XCTest 的 task-local 环境里会释放崩溃，
    /// 所以测试里创建的 MainActor 实例一律留着不释放，等进程退出时一起回收。
    private static var retained: [AnyObject] = []

    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-safe-file-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
        try super.tearDownWithError()
    }

    private func makeStore(_ name: String = "data.json") -> SafeFileStore {
        SafeFileStore(url: directory.appendingPathComponent(name))
    }

    func testWriteThenReadRoundTrips() throws {
        let store = makeStore()
        try store.write(Data("第一版".utf8))

        let result = store.read()
        XCTAssertEqual(result.data, Data("第一版".utf8))
        XCTAssertFalse(result.recoveredFromBackup)
    }

    func testSecondWriteKeepsPreviousVersionAsBackup() throws {
        let store = makeStore()
        try store.write(Data("v1".utf8))
        try store.write(Data("v2".utf8))

        XCTAssertEqual(store.read().data, Data("v2".utf8))
        let backup = try Data(contentsOf: store.backupURL)
        XCTAssertEqual(backup, Data("v1".utf8), "备份必须是上一版，而不是当前版")
    }

    func testCorruptPrimaryRecoversFromBackupAndRepairsIt() throws {
        let store = makeStore()
        try store.write(Data("v1".utf8))
        try store.write(Data("v2".utf8))
        // 模拟写到一半断电 / 被外部改坏
        try Data("{{{{".utf8).write(to: store.url)

        let result = store.read { data in
            String(data: data, encoding: .utf8) != "{{{{"
        }

        XCTAssertEqual(result.data, Data("v1".utf8))
        XCTAssertTrue(result.recoveredFromBackup)
        XCTAssertEqual(try Data(contentsOf: store.url), Data("v1".utf8), "恢复后主文件必须被修好")
    }

    func testEmptyPrimaryFallsBackToBackup() throws {
        let store = makeStore()
        try store.write(Data("v1".utf8))
        try store.write(Data("v2".utf8))
        try Data().write(to: store.url)

        let result = store.read()
        XCTAssertEqual(result.data, Data("v1".utf8))
        XCTAssertTrue(result.recoveredFromBackup)
    }

    func testNoBackupAndCorruptPrimaryReturnsNil() throws {
        let store = makeStore()
        try Data("坏数据".utf8).write(to: store.url)

        let result = store.read { data in
            String(data: data, encoding: .utf8) == "好数据"
        }

        XCTAssertNil(result.data, "主文件和备份都不可用时返回 nil，由调用方按空数据处理")
        XCTAssertFalse(result.recoveredFromBackup)
    }

    func testMissingFileReturnsNilWithoutCrashing() {
        let store = makeStore("missing.json")
        XCTAssertFalse(store.exists)
        XCTAssertNil(store.read().data)
    }

    func testRemoveDeletesPrimaryAndBackup() throws {
        let store = makeStore()
        try store.write(Data("v1".utf8))
        try store.write(Data("v2".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.backupURL.path))

        store.remove()

        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backupURL.path))
    }

    func testWriteCreatesIntermediateDirectories() throws {
        let nested = directory
            .appendingPathComponent("a", isDirectory: true)
            .appendingPathComponent("b", isDirectory: true)
            .appendingPathComponent("data.json")
        let store = SafeFileStore(url: nested)

        try store.write(Data("v1".utf8))

        XCTAssertEqual(store.read().data, Data("v1".utf8))
    }

    func testVoiceHistoryStoreRecoversFromBackup() throws {
        let fileURL = directory.appendingPathComponent("voice-history.json")
        let defaults = UserDefaults(suiteName: "kok.safe.history.\(UUID().uuidString)")!
        let store = VoiceHistoryStore(fileURL: fileURL, defaults: defaults)
        Self.retained.append(store)
        store.add(text: "第一条", targetApp: "备忘录")
        store.add(text: "第二条", targetApp: "备忘录")

        // 再写一次，让备份里留着第一条
        store.add(text: "第三条", targetApp: "备忘录")
        try Data("坏".utf8).write(to: fileURL)

        let recovered = VoiceHistoryStore(fileURL: fileURL, defaults: defaults)
        Self.retained.append(recovered)
        XCTAssertFalse(recovered.entries.isEmpty, "主文件损坏时必须从备份救回历史")
        XCTAssertTrue(recovered.entries.contains { $0.text == "第一条" })
    }
}
