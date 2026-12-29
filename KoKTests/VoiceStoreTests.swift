//
//  VoiceStoreTests.swift
//  KoKTests
//
//  语音输入的个人词典和本地历史：不碰真实 UserDefaults / Application Support。
//

import XCTest

@MainActor
final class VoiceStoreTests: XCTestCase {
    /// 这些 store 是默认 MainActor 隔离的类；同步测试方法结束时直接析构会撞上
    /// Swift 运行时的隔离析构问题（同 HotKeyRegistrationTests）。让它们活到进程结束。
    private static var retainedStores: [AnyObject] = []

    private var suiteName: String!
    private var defaults: UserDefaults!
    private var tempDirectory: URL!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "KoKTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-voice-store-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: tempDirectory)
        try await super.tearDown()
    }

    func testDictionaryTrimsDeduplicatesAndPersists() {
        let store = keep(VoiceDictionaryStore(defaults: defaults))
        XCTAssertTrue(store.add("  KoK  "))
        XCTAssertFalse(store.add("kok"))
        XCTAssertFalse(store.add("   "))
        XCTAssertEqual(store.terms, ["KoK"])

        XCTAssertTrue(store.add("OpenAI"))
        XCTAssertTrue(store.contextualStrings().isEmpty, "识别之前不得默认提交个人词条")
        store.appliesToSpeech = true
        XCTAssertEqual(store.contextualStrings(limit: 1), ["KoK"])

        let reloaded = keep(VoiceDictionaryStore(defaults: defaults))
        XCTAssertEqual(reloaded.terms, ["KoK", "OpenAI"])

        reloaded.remove("kok")
        XCTAssertEqual(reloaded.terms, ["OpenAI"])
    }

    func testStarterTermsSeedOnceAndStayRemovable() {
        let store = keep(VoiceDictionaryStore(defaults: defaults))
        store.seedStarterTermsIfNeeded()
        XCTAssertEqual(store.terms.count, VoiceDictionaryStore.starterTerms.count)
        XCTAssertTrue(store.terms.contains("SenseVoice"))

        store.remove("SenseVoice")
        store.seedStarterTermsIfNeeded()
        XCTAssertFalse(store.terms.contains("SenseVoice"))
    }

    func testHistoryStoresAndReloadsLocalText() {
        defaults.set(VoiceHistoryRetention.oneWeek.rawValue, forKey: VoiceHistoryStore.retentionKey)
        let url = tempDirectory.appendingPathComponent("history.json")

        let store = keep(VoiceHistoryStore(fileURL: url, defaults: defaults))
        store.add(text: " 你好，世界 ", targetApp: "备忘录")
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries[0].text, "你好，世界")
        XCTAssertEqual(store.entries[0].targetApp, "备忘录")

        let reloaded = keep(VoiceHistoryStore(fileURL: url, defaults: defaults))
        XCTAssertEqual(reloaded.entries.first?.text, "你好，世界")
        XCTAssertEqual(reloaded.entries.first?.targetApp, "备忘录")
    }

    func testFilteredHistoryExportDoesNotIncludeOtherRecords() {
        defaults.set(VoiceHistoryRetention.oneWeek.rawValue, forKey: VoiceHistoryStore.retentionKey)
        let store = keep(VoiceHistoryStore(fileURL: tempDirectory.appendingPathComponent("export.json"), defaults: defaults))
        store.add(text: "周五会议", targetApp: "Mail")
        store.add(text: "私人会议", targetApp: "Notes")
        let result = store.exportText(matching: "会议 mail")
        XCTAssertTrue(result.contains("周五会议"))
        XCTAssertFalse(result.contains("私人会议"))
        XCTAssertEqual(store.exportText(matching: "无匹配"), "")
        XCTAssertTrue(store.exportText().contains("私人会议"))
    }

    func testBatchDeleteUsesConfirmedTermsNotLaterMatches() {
        let store = keep(VoiceDictionaryStore(defaults: defaults))
        store.replaceAll(["KoK Mac", "KoK Voice", "Safari"])
        let selection = PersonalSearch.dictionary(store.terms, matching: "kok")
        XCTAssertTrue(store.add("KoK Later"))
        store.removeExactTerms(selection)
        XCTAssertEqual(keep(VoiceDictionaryStore(defaults: defaults)).terms, ["Safari", "KoK Later"])
    }

    func testHistoryRetentionNeverDoesNotStore() {
        defaults.set(VoiceHistoryRetention.never.rawValue, forKey: VoiceHistoryStore.retentionKey)
        let url = tempDirectory.appendingPathComponent("never.json")

        let store = keep(VoiceHistoryStore(fileURL: url, defaults: defaults))
        store.add(text: "不应该保存", targetApp: "Memo")
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testHistoryPrunesOldEntriesOnLoad() throws {
        let url = tempDirectory.appendingPathComponent("old.json")
        let old = VoiceHistoryEntry(
            id: UUID(),
            text: "旧记录",
            targetApp: "Memo",
            createdAt: Date().addingTimeInterval(-10 * 24 * 60 * 60)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        try encoder.encode([old]).write(to: url)

        defaults.set(VoiceHistoryRetention.oneWeek.rawValue, forKey: VoiceHistoryStore.retentionKey)
        let store = keep(VoiceHistoryStore(fileURL: url, defaults: defaults))
        XCTAssertTrue(store.entries.isEmpty)
    }

    private func keep(_ store: VoiceDictionaryStore) -> VoiceDictionaryStore {
        Self.retainedStores.append(store)
        return store
    }

    private func keep(_ store: VoiceHistoryStore) -> VoiceHistoryStore {
        Self.retainedStores.append(store)
        return store
    }
}
