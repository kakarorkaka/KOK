//
//  PersonalSearchTests.swift
//  KoKTests
//
//  历史与词典的本地搜索：只使用合成文本，不读取用户历史或词典。
//

import XCTest

final class PersonalSearchTests: XCTestCase {
    private let firstID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private let secondID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!

    func testResultsMatchSourceAndOutputOfSameRecordOnly() {
        let rows = [
            ResultStore.Record(id: firstID, kind: .translate, sourceText: "See you Friday", outputText: "周五见", engineName: "KoK", timestamp: .now),
            ResultStore.Record(id: secondID, kind: .translate, sourceText: "Saturday", outputText: "周六", engineName: "KoK", timestamp: .now)
        ]
        XCTAssertEqual(PersonalSearch.results(rows, matching: "周五 FRIDAY kok").map(\.id), [firstID])
        XCTAssertTrue(PersonalSearch.results(rows, matching: "周六 Friday").isEmpty)
        XCTAssertEqual(PersonalSearch.results(rows, matching: ""), rows)
    }

    func testEmptyAndWhitespaceQueriesKeepOriginalOrder() {
        let entries = [
            makeEntry(id: firstID, text: "合成记录甲", app: "备忘录"),
            makeEntry(id: secondID, text: "Synthetic record B", app: "Mail"),
        ]
        let terms = ["API Key", "深言科技", "SenseVoice"]

        XCTAssertEqual(PersonalSearch.history(entries, matching: "").map(\.id), [firstID, secondID])
        XCTAssertEqual(
            PersonalSearch.history(entries, matching: " \n\t\u{3000} ").map(\.id),
            [firstID, secondID]
        )
        XCTAssertEqual(PersonalSearch.dictionary(terms, matching: " \n "), terms)
        XCTAssertFalse(PersonalSearch.hasQuery("\u{3000}\n"))
    }

    func testChineseTermsMatchAllKeywordsAcrossTextAndSourceApp() {
        let first = makeEntry(id: firstID, text: "合成产品会议纪要", app: "微信")
        let second = makeEntry(id: secondID, text: "合成微信提醒", app: "日历")
        let third = makeEntry(id: UUID(), text: "合成项目会议", app: "微信")
        let entries = [first, second, third]

        XCTAssertEqual(PersonalSearch.history(entries, matching: "微信 会议").map(\.id), [firstID, third.id])
        XCTAssertEqual(PersonalSearch.history(entries, matching: "会议　微信").map(\.id), [firstID, third.id])
        XCTAssertEqual(PersonalSearch.history(entries, matching: "会议 纪要").map(\.id), [firstID])
        XCTAssertEqual(PersonalSearch.history(entries, matching: "产品会议").map(\.id), [firstID])
        XCTAssertTrue(PersonalSearch.history(entries, matching: "飞书 会议").isEmpty)
    }

    func testEnglishTermsIgnoreCaseDiacriticsWidthAndTokenOrder() {
        XCTAssertTrue(PersonalSearch.matches(query: "api key", fields: ["API Key"]))
        XCTAssertTrue(PersonalSearch.matches(query: "ＫＥＹ　ＡＰＩ", fields: ["API Key"]))
        XCTAssertTrue(PersonalSearch.matches(query: "API api key", fields: ["API Key"]))
        XCTAssertTrue(PersonalSearch.matches(query: "resume", fields: ["Résumé helper"]))
        XCTAssertFalse(PersonalSearch.matches(query: "api 网关", fields: ["API Key"]))
    }

    func testDictionaryFilteringPreservesSourceSpellingAndOrder() {
        let terms = ["API Key", "Apple Speech", "深言科技", "key rotation for API", "keyboard"]

        XCTAssertEqual(
            PersonalSearch.dictionary(terms, matching: "key api"),
            ["API Key", "key rotation for API"]
        )
        XCTAssertEqual(PersonalSearch.dictionary(terms, matching: "深言 科技"), ["深言科技"])
        XCTAssertTrue(PersonalSearch.dictionary(terms, matching: "key 网关").isEmpty)
    }

    func testHistorySearchKeepsEntryIdentityAndDoesNotMatchOtherRecords() {
        let first = makeEntry(id: firstID, text: "Load user profile", app: "Xcode")
        let second = makeEntry(id: secondID, text: "Profile image", app: "Chat")
        let entries = [first, second]

        let filtered = PersonalSearch.history(entries, matching: "xcode profile")
        XCTAssertEqual(filtered.map(\.id), [firstID])
        XCTAssertEqual(filtered.first?.text, first.text)
        XCTAssertEqual(filtered.first?.targetApp, first.targetApp)
        XCTAssertEqual(PersonalSearch.history(entries, matching: "XCODE").map(\.id), [firstID])
        XCTAssertEqual(PersonalSearch.history(entries, matching: "PROFILE").map(\.id), [firstID, secondID])
        XCTAssertTrue(PersonalSearch.history(entries, matching: "xcode image").isEmpty)
        XCTAssertTrue(PersonalSearch.history(entries, matching: "不存在的词组").isEmpty)
    }

    private func makeEntry(id: UUID, text: String, app: String) -> VoiceHistoryEntry {
        VoiceHistoryEntry(
            id: id,
            text: text,
            targetApp: app,
            createdAt: Date(timeIntervalSince1970: 0)
        )
    }
}
