//
//  GlossaryTests.swift
//  KoKTests
//
//  术语表：一处维护，翻译 / 对话 / OCR 都生效；可导入导出、可关闭。
//

import XCTest

@MainActor
final class GlossaryTests: XCTestCase {

    /// Swift 6.3 的 isolated deinit 在 XCTest 下会释放崩溃，实例统一留着。
    private static var retained: [AnyObject] = []
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var store: VoiceDictionaryStore!

    override func setUp() {
        super.setUp()
        suiteName = "kok.glossary.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        store = VoiceDictionaryStore(defaults: defaults)
        Self.retained.append(store)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        store = nil
        super.tearDown()
    }

    func testPromptBlockListsTermsVerbatim() {
        let block = Glossary.promptBlock(terms: ["DeepSeek", "  混元 ASR  ", ""])
        XCTAssertTrue(block.contains("DeepSeek"))
        XCTAssertTrue(block.contains("混元 ASR"))
        XCTAssertTrue(block.contains("原样保留"), "必须明确要求模型不要意译专有名词")
        XCTAssertFalse(block.contains("、\n"), "空词不能留下多余的分隔符")
    }

    func testEmptyTermsProduceEmptyBlock() {
        XCTAssertEqual(Glossary.promptBlock(terms: []), "")
        XCTAssertEqual(Glossary.appending(to: "原有提示词", terms: []), "原有提示词")
    }

    func testAppendingKeepsExistingPrompt() {
        let merged = Glossary.appending(to: "原有提示词", terms: ["DeepSeek"])
        XCTAssertTrue(merged.hasPrefix("原有提示词"))
        XCTAssertTrue(merged.contains("DeepSeek"))
    }

    func testPromptBlockIsNilWhenDictionaryEmpty() {
        XCTAssertNil(store.promptBlock())
    }

    func testPromptBlockRespectsToggle() {
        store.add("DeepSeek")
        XCTAssertNotNil(store.promptBlock())

        store.appliesToText = false
        XCTAssertNil(store.promptBlock(), "关掉开关后不应再往提示词里塞术语表")

        store.appliesToText = true
        XCTAssertNotNil(store.promptBlock())
    }

    func testPromptBlockIsLimitedToAvoidLongPrompts() {
        for index in 0..<(VoiceDictionaryStore.promptTermLimit + 10) {
            store.add("term-\(index)")
        }
        let block = try? XCTUnwrap(store.promptBlock())
        XCTAssertTrue(block?.contains("term-0") == true)
        XCTAssertFalse(block?.contains("term-\(VoiceDictionaryStore.promptTermLimit)") == true,
                       "超过上限的词不应进提示词")
    }

    func testImportSkipsBlanksAndDuplicates() {
        store.add("DeepSeek")
        let added = store.importText("DeepSeek\n\n  混元 ASR  \nSenseVoice\n\n")

        XCTAssertEqual(added, 2, "重复词和空行不计入新增")
        XCTAssertEqual(Set(store.terms), ["DeepSeek", "混元 ASR", "SenseVoice"])
    }

    func testExportRoundTripsThroughImport() {
        store.replaceAll(["A", "B", "C"])
        let exported = store.exportText()

        let other = VoiceDictionaryStore(defaults: defaults)
        Self.retained.append(other)
        other.replaceAll([])
        XCTAssertEqual(other.importText(exported), 3)
        XCTAssertEqual(other.terms, ["A", "B", "C"])
    }

    func testReplaceAllDropsDuplicatesAndRespectsLimit() {
        store.replaceAll(["A", "a", "B", "  ", "C"])
        XCTAssertEqual(store.terms, ["A", "B", "C"], "大小写重复只留一个，空词丢弃")
    }

    func testFilteredByKeyword() {
        store.replaceAll(["DeepSeek", "混元 ASR", "SenseVoice"])
        XCTAssertEqual(store.filtered(by: "deep"), ["DeepSeek"])
        XCTAssertEqual(store.filtered(by: "  "), store.terms, "空关键词返回全部")
    }

    func testChatPayloadCarriesGlossaryBlock() {
        let shared = VoiceDictionaryStore.shared
        let previous = shared.terms
        let previousToggle = shared.appliesToText
        defer {
            shared.replaceAll(previous)
            shared.appliesToText = previousToggle
        }

        shared.replaceAll(["KoK专用词"])
        shared.appliesToText = true

        let viewModel = ChatViewModel()
        Self.retained.append(viewModel)
        viewModel.activeAction = .chat
        viewModel.messages = [ChatMessage(role: .user, parts: [.text("你好")])]

        let payload = viewModel.buildPayload()
        let system = payload.first { $0.role == .system }
        XCTAssertTrue(system?.content.contains("KoK专用词") == true, "对话请求必须带上术语表")
    }
}
