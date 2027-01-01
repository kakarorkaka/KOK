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

    func testPromptBlockListsTermsVerbatim() async {
        let block = Glossary.promptBlock(terms: ["DeepSeek", "  混元 ASR  ", ""])
        XCTAssertTrue(block.contains("DeepSeek"))
        XCTAssertTrue(block.contains("混元 ASR"))
        XCTAssertTrue(block.contains("原样保留"), "必须明确要求模型不要意译专有名词")
        XCTAssertFalse(block.contains("、\n"), "空词不能留下多余的分隔符")
    }

    func testEmptyTermsProduceEmptyBlock() async {
        XCTAssertEqual(Glossary.promptBlock(terms: []), "")
        XCTAssertEqual(Glossary.appending(to: "原有提示词", terms: []), "原有提示词")
    }

    func testAppendingKeepsExistingPrompt() async {
        let merged = Glossary.appending(to: "原有提示词", terms: ["DeepSeek"])
        XCTAssertTrue(merged.hasPrefix("原有提示词"))
        XCTAssertTrue(merged.contains("DeepSeek"))
    }

    func testPromptBlockIsNilWhenDictionaryEmpty() async {
        XCTAssertNil(store.promptBlock(matching: "DeepSeek"))
    }

    func testPromptBlockRespectsToggle() async {
        store.add("DeepSeek")
        XCTAssertNotNil(store.promptBlock(matching: "DeepSeek"))

        store.appliesToText = false
        XCTAssertNil(store.promptBlock(matching: "DeepSeek"), "关掉开关后不应再往提示词里塞术语表")
        XCTAssertTrue(store.polishTerms(matching: "DeepSeek").isEmpty)

        store.appliesToText = true
        XCTAssertNotNil(store.promptBlock(matching: "DeepSeek"))
    }

    func testPromptBlockIsLimitedToAvoidLongPrompts() async throws {
        for index in 0..<(VoiceDictionaryStore.promptTermLimit + 10) {
            store.add("term-\(index)")
        }
        let block = try XCTUnwrap(store.promptBlock(matching: store.terms.joined(separator: " ")))
        XCTAssertTrue(block.contains("term-0"))
        XCTAssertFalse(block.contains("term-\(VoiceDictionaryStore.promptTermLimit)"))
        XCTAssertEqual(store.polishTerms(matching: "term-39"), ["term-39"], "应先匹配再限量")
    }

    func testMatchesLiteralTermsWithoutLeakingOtherEntries() async {
        store.replaceAll(["Ann", "API", "深言科技", "C++", "API Key", "Project D", "InternalOnly"])
        XCTAssertNil(store.promptBlock(matching: ""))
        XCTAssertNil(store.promptBlock(matching: "annual RAPID API_V2 API2"))
        XCTAssertEqual(store.polishTerms(matching: "annual / ann 在深言科技用 C++ 调试api key。"),
                       ["Ann", "API", "深言科技", "C++", "API Key"])
        XCTAssertEqual(store.polishTerms(matching: "C++ 和 C++"), ["C++"])
    }

    func testOnlyDictationCanMatchSeparatedEnglishWords() async {
        store.replaceAll(["DeepSeek", "loadUserProfile", "Fn", "InternalOnly", "张三"])
        let transcript = "用 deep  Seek 处理 Load User profile，再试 FN。"
        XCTAssertEqual(store.polishTerms(matching: transcript), ["Fn"])
        XCTAssertEqual(store.dictationTerms(matching: transcript), ["Fn", "DeepSeek", "loadUserProfile"])
        for text in ["Deep, Seek", "Deep\nSeek", "Deep. Seek", "xDeep Seek", "_deep seek",
                     "Deep SeekX", "Deep Seek_v2", "Deep Seek1", "Deep Sea", "张 三"] {
            XCTAssertTrue(store.dictationTerms(matching: text).isEmpty, text)
        }
        store.appliesToText = false
        XCTAssertTrue(store.dictationTerms(matching: transcript).isEmpty)
    }

    func testDictationTermLimitGivesPriorityToExactSpellings() async {
        XCTAssertEqual(Glossary.matchingDictationTerms(in: "deep seek, load user profile, JSON",
            terms: ["DeepSeek", "loadUserProfile", "JSON"], limit: 2), ["JSON", "DeepSeek"])
    }

    func testSpeechHintsRequireIndependentConsentAndAreBounded() async {
        store.replaceAll((0..<40).map { "Hint\($0)" })
        XCTAssertTrue(store.contextualStrings().isEmpty)
        XCTAssertEqual(store.polishTerms(matching: "Hint15"), ["Hint15"])
        store.appliesToSpeech = true
        store.appliesToText = false
        let restored = VoiceDictionaryStore(defaults: defaults)
        Self.retained.append(restored)
        XCTAssertNil(restored.promptBlock(matching: "Hint15"))
        XCTAssertEqual(restored.contextualStrings(limit: 100).count, 24)
        XCTAssertTrue(restored.contextualStrings(limit: -1).isEmpty)
        restored.appliesToSpeech = false
        XCTAssertTrue(restored.contextualStrings().isEmpty)
    }

    func testImportSkipsBlanksAndDuplicates() async {
        store.add("DeepSeek")
        let added = store.importText("DeepSeek\n\n  混元 ASR  \nSenseVoice\n\n")

        XCTAssertEqual(added, 2, "重复词和空行不计入新增")
        XCTAssertEqual(Set(store.terms), ["DeepSeek", "混元 ASR", "SenseVoice"])
    }

    func testExportRoundTripsThroughImport() async {
        store.replaceAll(["A", "B", "C"])
        let exported = store.exportText()

        let other = VoiceDictionaryStore(defaults: defaults)
        Self.retained.append(other)
        other.replaceAll([])
        XCTAssertEqual(other.importText(exported), 3)
        XCTAssertEqual(other.terms, ["A", "B", "C"])
    }

    func testReplaceAllDropsDuplicatesAndRespectsLimit() async {
        store.replaceAll(["A", "a", "B", "  ", "C"])
        XCTAssertEqual(store.terms, ["A", "B", "C"], "大小写重复只留一个，空词丢弃")
    }

    func testFilteredByKeyword() async {
        store.replaceAll(["DeepSeek", "混元 ASR", "SenseVoice"])
        XCTAssertEqual(store.filtered(by: "deep"), ["DeepSeek"])
        XCTAssertEqual(store.filtered(by: "  "), store.terms, "空关键词返回全部")
    }

    func testChatAndTranslationPromptsMatchOnlyCurrentInput() async {
        let shared = VoiceDictionaryStore.shared
        let previous = shared.terms
        let previousToggle = shared.appliesToText
        defer {
            shared.replaceAll(previous)
            shared.appliesToText = previousToggle
        }

        shared.replaceAll(["KoK专用词", "私有测试词条", "旧轮次项目"])
        shared.appliesToText = true

        let viewModel = ChatViewModel()
        Self.retained.append(viewModel)
        viewModel.activeAction = .chat
        viewModel.messages = [ChatMessage(role: .user, content: "旧轮次项目"),
                              ChatMessage(role: .assistant, content: "收到"),
                              ChatMessage(role: .user, content: "请解释 KoK专用词")]

        let payload = viewModel.buildPayload()
        let system = payload.first { $0.role == .system }
        XCTAssertTrue(system?.content.contains("KoK专用词") == true, "对话请求必须带上术语表")
        XCTAssertFalse(system?.content.contains("旧轮次项目") == true)
        XCTAssertFalse(system?.content.contains("私有测试词条") == true)

        let target = TranslationTarget(code: "ZH", languageName: "Chinese", sourceName: "English")
        let prompt = UnifiedTranslationService().messages(for: "KoK专用词", target: target)[0].content
        XCTAssertTrue(prompt.contains("KoK专用词"))
        XCTAssertFalse(prompt.contains("私有测试词条"))
    }
}
