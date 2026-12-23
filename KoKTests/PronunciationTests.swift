//
//  PronunciationTests.swift
//  KoKTests
//
//  朗读（发音）的纯逻辑与卡片状态：
//  - 文本准备：合并空白、空内容、上限截断
//  - 语言选择：源文本看文字脚本，译文看翻译方向；单英文词不能猜成别的语言
//  - 卡片按钮：同一位置再点一次停止；换位置会先停旧的；迟到的 didCancel 不误停新朗读
//
//  测试不发声：SystemSpeechEngine 换成记录调用的 FakeSpeech。
//

import XCTest
import AppKit

@MainActor
final class PronunciationTests: XCTestCase {

    final class FakeSpeech: SpeechEngine {
        struct Call: Equatable {
            let id: UUID
            let text: String
            let language: String
        }

        var onFinish: ((UUID) -> Void)?
        private(set) var calls: [Call] = []
        private(set) var stopCount = 0
        var canSpeak = true

        func speak(id: UUID, text: String, language: String) -> Bool {
            guard canSpeak else { return false }
            calls.append(Call(id: id, text: text, language: language))
            return true
        }

        func stop() {
            stopCount += 1
        }

        /// 模拟一段朗读自然结束（或旧的朗读被取消后迟到的回调）
        func finish(_ id: UUID? = nil) {
            guard let id = id ?? calls.last?.id else { return }
            onFinish?(id)
        }
    }

    private var tempDirectory: URL!
    private var speech: FakeSpeech!
    private var viewModel: ChatViewModel!

    override func setUp() async throws {
        try await super.setUp()
        UserDefaults.standard.removeObject(forKey: "translation_direction")

        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-pronunciation-\(UUID().uuidString)", isDirectory: true)
        speech = FakeSpeech()
        viewModel = ChatViewModel(
            resultStore: ResultStore(directory: tempDirectory),
            conversationStore: ConversationStore(directory: tempDirectory.appendingPathComponent("conversation", isDirectory: true)),
            speech: speech
        )
        viewModel.direction = .auto
    }

    override func tearDown() async throws {
        viewModel.stopPronunciation()
        UserDefaults.standard.removeObject(forKey: "translation_direction")
        try? FileManager.default.removeItem(at: tempDirectory)
        try await super.tearDown()
    }

    private func translationCard(
        source: String = "hello",
        result: String = "你好",
        state: ChatMessage.TransformState? = nil
    ) -> ChatMessage {
        ChatMessage(
            role: .assistant,
            parts: [.text(result)],
            transformSource: source,
            transformActionId: ChatAction.translate.rawValue,
            transformState: state
        )
    }

    // MARK: - 文本准备

    func testPrepareCollapsesWhitespaceAndKeepsTextShort() throws {
        let prepared = try XCTUnwrap(PronunciationText.prepare("  hello \n\t world  "))
        XCTAssertEqual(prepared.text, "hello world")
        XCTAssertFalse(prepared.wasTruncated)
        XCTAssertNil(PronunciationText.prepare(" \n\t "))
    }

    func testPrepareCapsLongSelectionsAtTheCharacterLimit() throws {
        let long = String(repeating: "a", count: PronunciationText.maxCharacters + 20)
        let prepared = try XCTUnwrap(PronunciationText.prepare(long))
        XCTAssertEqual(prepared.text.count, PronunciationText.maxCharacters)
        XCTAssertTrue(prepared.wasTruncated)
        XCTAssertEqual(PronunciationText.prepare(String(repeating: "a", count: PronunciationText.maxCharacters))?.wasTruncated, false)
    }

    // MARK: - 语言选择

    func testSourceLanguageFollowsTheWritingSystem() {
        XCTAssertEqual(PronunciationLanguage.sourceLanguage(for: "你好，世界"), "zh-CN")
        XCTAssertEqual(PronunciationLanguage.sourceLanguage(for: "こんにちは"), "ja-JP")
        XCTAssertEqual(PronunciationLanguage.sourceLanguage(for: "안녕하세요"), "ko-KR")
        XCTAssertEqual(
            PronunciationLanguage.sourceLanguage(for: "Bonjour, comment allez-vous ?"),
            "fr-FR"
        )
        XCTAssertEqual(
            PronunciationLanguage.sourceLanguage(for: "我在用 Xcode 写 Swift"),
            "zh-CN",
            "中文句子里的英文术语不能把整句带去英语声音"
        )
    }

    func testSingleEnglishWordsDoNotGetMisidentifiedAsOtherLanguages() {
        // NLLanguageRecognizer 对单个英文词经常给低置信度的别的语言：
        // apple → 土耳其语 0.13、resume → 丹麦语 0.40。不能把这种猜测当成声音。
        XCTAssertEqual(PronunciationLanguage.sourceLanguage(for: "apple"), "en-US")
        XCTAssertEqual(PronunciationLanguage.sourceLanguage(for: "resume"), "en-US")
        XCTAssertEqual(PronunciationLanguage.sourceLanguage(for: "hello"), "en-US")
    }

    func testResultLanguageFollowsTheTranslationTarget() {
        XCTAssertEqual(
            PronunciationLanguage.resultLanguage(sourceText: "hello", direction: .auto),
            "zh-CN"
        )
        XCTAssertEqual(
            PronunciationLanguage.resultLanguage(sourceText: "你好", direction: .auto),
            "en-US"
        )
        XCTAssertEqual(
            PronunciationLanguage.resultLanguage(sourceText: "hello", direction: .ja),
            "ja-JP"
        )
        XCTAssertEqual(
            PronunciationLanguage.resultLanguage(sourceText: "hello", direction: .ko),
            "ko-KR"
        )
    }

    // MARK: - 卡片按钮的状态机

    func testSourceAndResultSpeakWithTheirOwnLanguages() {
        let card = translationCard()

        XCTAssertEqual(viewModel.pronounceSource(of: card), .started(truncated: false))
        XCTAssertEqual(speech.calls.count, 1)
        XCTAssertEqual(speech.calls.last?.text, "hello")
        XCTAssertEqual(speech.calls.last?.language, "en-US")
        XCTAssertEqual(viewModel.speakingPronunciation, .source(card.id))

        XCTAssertEqual(viewModel.pronounceResult(of: card), .started(truncated: false))
        XCTAssertEqual(speech.calls.count, 2)
        XCTAssertEqual(speech.calls.last?.text, "你好")
        XCTAssertEqual(speech.calls.last?.language, "zh-CN")
        XCTAssertEqual(viewModel.speakingPronunciation, .result(card.id))
        XCTAssertGreaterThanOrEqual(speech.stopCount, 1, "换一段朗读前要先停掉旧的")
    }

    func testClickingTheSameButtonAgainStops() {
        let card = translationCard()
        XCTAssertEqual(viewModel.pronounceSource(of: card), .started(truncated: false))
        let stopsAfterStart = speech.stopCount

        XCTAssertEqual(viewModel.pronounceSource(of: card), .stopped)
        XCTAssertNil(viewModel.speakingPronunciation)
        XCTAssertEqual(speech.stopCount, stopsAfterStart + 1)
        XCTAssertEqual(speech.calls.count, 1, "停止不应该再发一次朗读")

        // 停下之后同一个按钮仍可重新开始
        XCTAssertEqual(viewModel.pronounceSource(of: card), .started(truncated: false))
        XCTAssertEqual(speech.calls.count, 2)
    }

    func testLateCancelFromReplacedUtteranceDoesNotClearNewSpeech() {
        let card = translationCard()
        viewModel.pronounceSource(of: card)
        let first = speech.calls[0].id
        viewModel.pronounceResult(of: card)
        let second = speech.calls[1].id

        // 旧句子的 didCancel 晚到：不能把新朗读的状态清空
        speech.finish(first)
        XCTAssertEqual(viewModel.speakingPronunciation, .result(card.id))

        speech.finish(second)
        XCTAssertNil(viewModel.speakingPronunciation, "当前这一句读完后按钮要恢复成朗读")
    }

    func testNoVoiceLeavesNoActiveState() {
        speech.canSpeak = false
        let card = translationCard()

        XCTAssertEqual(viewModel.pronounceSource(of: card), .unavailable)
        XCTAssertNil(viewModel.speakingPronunciation)
        XCTAssertTrue(speech.calls.isEmpty)

        viewModel.presentPronunciationOutcome(.unavailable)
        XCTAssertEqual(viewModel.notice, "这台 Mac 没有可用的朗读声音")
    }

    func testLongTextIsTruncatedAndExplained() {
        let long = String(repeating: "a", count: PronunciationText.maxCharacters + 30)
        let card = translationCard(source: long)

        let outcome = viewModel.pronounceSource(of: card)
        XCTAssertEqual(outcome, .started(truncated: true))
        XCTAssertEqual(speech.calls.last?.text.count, PronunciationText.maxCharacters)

        viewModel.presentPronunciationOutcome(outcome)
        XCTAssertEqual(viewModel.notice, "内容较长，只朗读前 \(PronunciationText.maxCharacters) 字")
    }

    func testEmptyAndFailedResultsAreNotPronounced() {
        let failed = translationCard(result: "（处理失败）", state: .failed)
        XCTAssertEqual(viewModel.pronounceResult(of: failed), .empty)
        XCTAssertTrue(speech.calls.isEmpty)

        let empty = translationCard(result: "")
        XCTAssertEqual(viewModel.pronounceResult(of: empty), .empty)
        XCTAssertTrue(speech.calls.isEmpty)
    }

    func testResultUsesTheSelectedTranslationDirection() {
        viewModel.direction = .ja
        let card = translationCard(source: "hello", result: "こんにちは")
        viewModel.pronounceResult(of: card)
        XCTAssertEqual(speech.calls.last?.language, "ja-JP")
    }

    // MARK: - ⌥L 选中文字

    func testSelectionToggleUsesTextAndStopsWhenTextIsUnchanged() {
        XCTAssertEqual(viewModel.pronounceSelection("resume"), .started(truncated: false))
        XCTAssertEqual(speech.calls.last?.text, "resume")
        XCTAssertEqual(speech.calls.last?.language, "en-US", "resume 不能被识别成丹麦语")
        XCTAssertEqual(viewModel.speakingPronunciation, .selection)

        XCTAssertEqual(viewModel.pronounceSelection("resume"), .stopped)
        XCTAssertNil(viewModel.speakingPronunciation)

        // 选中的内容换了：直接读新的，而不是当作同一次朗读的停止
        let french = "Bonjour, comment allez-vous ?"
        XCTAssertEqual(viewModel.pronounceSelection(french), .started(truncated: false))
        XCTAssertEqual(speech.calls.last?.text, french)
        XCTAssertEqual(speech.calls.last?.language, "fr-FR")
    }

    func testStopIsIdempotentAndClearsActiveState() {
        viewModel.pronounceSelection("hello")
        let stopsBefore = speech.stopCount
        viewModel.stopPronunciation()
        XCTAssertNil(viewModel.speakingPronunciation)
        XCTAssertEqual(speech.stopCount, stopsBefore + 1)

        viewModel.stopPronunciation()
        XCTAssertEqual(speech.stopCount, stopsBefore + 1, "没在朗读时不应再次打扰引擎")
    }
}
