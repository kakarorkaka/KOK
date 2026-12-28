//
//  ConversationArchiveTests.swift
//  KoKTests
//
//  会话归档纯转换的回归：落盘时的中断标记、旧档的保守降级、生成结果图片的文件名 / 文本语义。
//  全部是内存里的转换，不读写用户文件、不启动窗口，也不调用模型。
//

import XCTest
import Foundation

@MainActor
final class ConversationArchiveTests: XCTestCase {

    // MARK: - 写入：状态与中断

    func testCompletedTransformCardIsStoredAsExplicitComplete() {
        let card = ChatMessage(
            role: .assistant,
            parts: [.text("你好，世界")],
            transformSource: "hello world",
            transformActionId: ChatAction.translate.rawValue
        )
        let stored = ConversationArchive.storedMessage(from: card, runningCardId: nil, runningChatId: nil)
        XCTAssertEqual(stored?.transformState, .complete, "完整完成必须显式写成 complete，不能靠缺字段")
        XCTAssertEqual(stored?.incomplete, false)
    }

    func testRunningTransformCardIsStoredAsInterrupted() {
        let card = ChatMessage(
            role: .assistant,
            parts: [.text("半截")],
            transformSource: "hello world",
            transformActionId: ChatAction.translate.rawValue
        )
        let running = ConversationArchive.storedMessage(from: card, runningCardId: card.id, runningChatId: nil)
        XCTAssertEqual(running?.transformState, .interrupted, "落盘时还在跑的卡片不能写成 complete")
        XCTAssertEqual(running?.text, "半截", "已经流出的内容要保留")
        XCTAssertEqual(running?.incomplete, false, "transformState 与普通回答的 incomplete 互不越界")

        let settled = ConversationArchive.storedMessage(from: card, runningCardId: UUID(), runningChatId: nil)
        XCTAssertEqual(settled?.transformState, .complete, "别的卡片在跑不影响这张已完成的卡")
    }

    func testAllTransformStatesRoundTrip() {
        let cases: [(ChatMessage.TransformState?, ConversationStore.StoredTransformState, ChatMessage.TransformState?)] = [
            (nil, .complete, nil),
            (.failed, .failed, .failed),
            (.aborted, .aborted, .aborted),
            (.truncated, .truncated, .truncated),
            (.interrupted, .interrupted, .interrupted),
        ]
        for (runtime, archived, restoredState) in cases {
            let card = ChatMessage(
                role: .assistant,
                parts: [.text("半截")],
                transformSource: "hello",
                transformActionId: ChatAction.translate.rawValue,
                transformState: runtime
            )
            let stored = ConversationArchive.storedMessage(from: card, runningCardId: nil, runningChatId: nil)
            XCTAssertEqual(stored?.transformState, archived)
            let items = [stored].compactMap { $0 }
            let restored = ConversationArchive.restoredMessages(from: items, imageLookup: { _ in nil }).first
            XCTAssertEqual(restored?.transformState, restoredState)
        }
    }

    func testRunningChatAnswerIsStoredAsIncomplete() {
        let answer = ChatMessage(id: UUID(), role: .assistant, parts: [.text("半截回答")])
        XCTAssertEqual(
            ConversationArchive.storedMessage(from: answer, runningCardId: nil, runningChatId: answer.id)?.incomplete,
            true,
            "还在流式输出的回答落盘时必须写成不完整"
        )
        XCTAssertEqual(
            ConversationArchive.storedMessage(from: answer, runningCardId: nil, runningChatId: UUID())?.incomplete,
            false,
            "已经收尾的回答不受影响"
        )

        var alreadyIncomplete = answer
        alreadyIncomplete.incomplete = true
        XCTAssertEqual(
            ConversationArchive.storedMessage(from: alreadyIncomplete, runningCardId: nil, runningChatId: nil)?.incomplete,
            true,
            "已经标成不完整的回答继续保留标记"
        )
    }

    // MARK: - 写入：内容与图片

    func testEmptyMessageIsNotStoredButImageOnlyMessageIs() {
        let empty = ChatMessage(role: .assistant, parts: [])
        XCTAssertNil(ConversationArchive.storedMessage(from: empty, runningCardId: nil, runningChatId: nil))

        let image = makeImage(named: "only.png")
        let imageOnly = ChatMessage(role: .assistant, parts: [.generatedImage(image)])
        let stored = ConversationArchive.storedMessage(from: imageOnly, runningCardId: nil, runningChatId: nil)
        XCTAssertEqual(stored?.text, "")
        XCTAssertEqual(stored?.generatedImageFile, "only.png")
    }

    func testInputImagesAreDroppedAndOnlyFirstGeneratedImageFileIsStored() {
        let attachment = ImageAttachment(base64: "AAAA", mimeType: "image/png", width: 1, height: 1, byteCount: 3)
        let first = makeImage(named: "first.png")
        let second = makeImage(named: "second.png")
        let message = ChatMessage(
            role: .assistant,
            parts: [
                .image(attachment),
                .text("前"),
                .generatedImage(first),
                .text("后"),
                .generatedImage(second),
            ]
        )
        let stored = ConversationArchive.storedMessage(from: message, runningCardId: nil, runningChatId: nil)
        XCTAssertEqual(stored?.text, "前后", "纯文字片段按原顺序拼接")
        XCTAssertEqual(stored?.generatedImageFile, "first.png", "只记第一张生成结果图片的文件名")
        XCTAssertEqual(stored?.role, "assistant")
    }

    func testHiddenAndTransformMetadataSurviveRoundTrip() {
        let card = ChatMessage(
            role: .assistant,
            parts: [.text("你好")],
            hidden: true,
            transformSource: "hello",
            transformActionId: ChatAction.summarize.rawValue,
            transformState: .aborted
        )
        let stored = ConversationArchive.storedMessage(from: card, runningCardId: nil, runningChatId: nil)
        XCTAssertEqual(stored?.hidden, true)
        XCTAssertEqual(stored?.transformSource, "hello")
        XCTAssertEqual(stored?.transformActionId, "summarize")
        XCTAssertEqual(stored?.transformState, .aborted)

        let items = [stored].compactMap { $0 }
        let restored = ConversationArchive.restoredMessages(from: items, imageLookup: { _ in nil }).first
        XCTAssertEqual(restored?.hidden, true)
        XCTAssertEqual(restored?.transformSource, "hello")
        XCTAssertEqual(restored?.transformActionId, "summarize")
        XCTAssertEqual(restored?.transformState, .aborted)
    }

    func testStoredArchiveRoundTripsThroughJSON() throws {
        let message = ChatMessage(
            role: .assistant,
            parts: [.text("半截")],
            transformSource: "hello",
            transformActionId: ChatAction.translate.rawValue,
            transformState: .truncated,
            incomplete: true
        )
        let stored = try XCTUnwrap(ConversationArchive.storedMessage(from: message, runningCardId: nil, runningChatId: nil))
        let data = try JSONEncoder().encode([stored])
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(rows.first?["transformState"] as? String, "truncated")
        XCTAssertEqual(rows.first?["incomplete"] as? Bool, true)

        let decoded = try JSONDecoder().decode([ConversationStore.StoredMessage].self, from: data)
        let restored = ConversationArchive.restoredMessages(from: decoded, imageLookup: { _ in nil }).first
        XCTAssertEqual(restored?.transformState, .truncated)
        XCTAssertEqual(restored?.incomplete, true)
    }

    // MARK: - 恢复：旧档

    func testLegacyArchiveCardsAreRestoredConservatively() {
        let cases: [(String, ChatMessage.TransformState?)] = [
            ("（处理失败）", .failed),
            ("（超时中止）", .failed),
            ("（没有返回内容）", .failed),
            ("  （处理失败）\n", .failed),
            ("半截译文", .truncated),
            ("（其它说明）", .truncated),
            ("处理失败", .truncated),
            ("(处理失败)", .truncated),
            ("（）", .truncated),
            ("（处理失败）多余", .truncated),
        ]
        for (text, expected) in cases {
            let item = makeStored(text: text, transformSource: "hello", transformState: nil)
            XCTAssertEqual(
                ConversationArchive.transformState(for: item),
                expected,
                "旧档没有状态字段时按文案保守降级：\(text)"
            )
        }
    }

    func testExplicitStateWinsOverLegacyFailureText() {
        let complete = makeStored(text: "（处理失败）", transformSource: "hello", transformState: .complete)
        XCTAssertNil(
            ConversationArchive.transformState(for: complete),
            "显式 complete 就是完整完成，即便文案恰好长得像失败说明"
        )

        let aborted = makeStored(text: "（处理失败）", transformSource: "hello", transformState: .aborted)
        XCTAssertEqual(ConversationArchive.transformState(for: aborted), .aborted)
    }

    func testNonTransformMessageNeverGetsTransformState() {
        let item = makeStored(
            role: "assistant",
            text: "（处理失败）",
            transformSource: nil,
            transformState: .failed
        )
        XCTAssertNil(ConversationArchive.transformState(for: item))

        let restored = ConversationArchive.restoredMessages(from: [item], imageLookup: { _ in nil }).first
        XCTAssertNil(restored?.transformState, "普通问答回答不带变换状态")
        XCTAssertEqual(restored?.content, "（处理失败）", "原文照常保留")
    }

    func testLegacyJSONWithoutStateFieldsRestoresConservatively() throws {
        let json = """
        [
          {"role":"assistant","text":"（处理失败）","hidden":false,"transformSource":"hello","transformActionId":"translate"},
          {"role":"assistant","text":"半截译文","hidden":false,"transformSource":"hello world","transformActionId":"translate"},
          {"role":"user","text":"下一句","hidden":false}
        ]
        """
        let decoded = try JSONDecoder().decode([ConversationStore.StoredMessage].self, from: Data(json.utf8))
        let restored = ConversationArchive.restoredMessages(from: decoded, imageLookup: { _ in nil })
        XCTAssertEqual(restored.count, 3)
        XCTAssertEqual(restored[0].transformState, .failed)
        XCTAssertEqual(restored[1].transformState, .truncated)
        XCTAssertNil(restored[2].transformState)
        XCTAssertEqual(restored[2].incomplete, false, "旧档缺 incomplete 字段按完整处理")
    }

    // MARK: - 恢复：中断与逐条容错

    func testIncompleteAnswerKeepsItsFlagAfterRestore() {
        let flagged = makeStored(role: "assistant", text: "半截回答", incomplete: true)
        let restored = ConversationArchive.restoredMessages(from: [flagged], imageLookup: { _ in nil }).first
        XCTAssertEqual(restored?.incomplete, true)
        XCTAssertFalse(restored?.canCopyContent ?? true, "不完整回答不能当成完整内容复制")

        let legacy = makeStored(role: "assistant", text: "完整回答")
        let restoredLegacy = ConversationArchive.restoredMessages(from: [legacy], imageLookup: { _ in nil }).first
        XCTAssertEqual(restoredLegacy?.incomplete, false)
        XCTAssertTrue(restoredLegacy?.canCopyContent ?? false)
    }

    func testInterruptedCardCannotBeCopiedAfterRestore() {
        let item = makeStored(
            role: "assistant",
            text: "半截",
            transformSource: "hello world",
            transformActionId: ChatAction.translate.rawValue,
            transformState: .interrupted
        )
        let restored = ConversationArchive.restoredMessages(from: [item], imageLookup: { _ in nil }).first
        XCTAssertEqual(restored?.transformState, .interrupted)
        XCTAssertEqual(restored?.content, "半截")
        XCTAssertFalse(restored?.canCopyContent ?? true)
        XCTAssertFalse(restored?.canReplaceSource ?? true)
    }

    func testUnknownRoleAndContentlessMessagesAreDroppedIndividually() {
        let items: [ConversationStore.StoredMessage] = [
            makeStored(role: "tool", text: "未知角色"),
            makeStored(role: "assistant", text: ""),
            makeStored(role: "user", text: ""),
            makeStored(role: "assistant", text: "", generatedImageFile: "missing.png"),
            makeStored(role: "assistant", text: "保留一"),
            makeStored(role: "user", text: "保留二"),
        ]
        let restored = ConversationArchive.restoredMessages(from: items, imageLookup: { _ in nil })
        XCTAssertEqual(restored.map(\.content), ["保留一", "保留二"])
        XCTAssertEqual(restored.map(\.role), [.assistant, .user])
    }

    // MARK: - 恢复：图片语义

    func testGeneratedImageIsRestoredBeforeText() {
        let image = makeImage(named: "answer.png")
        let item = makeStored(text: "说明", generatedImageFile: "answer.png")
        let restored = ConversationArchive.restoredMessages(from: [item], imageLookup: { name in
            name == "answer.png" ? image : nil
        }).first
        XCTAssertEqual(restored?.parts, [.generatedImage(image), .text("说明")], "恢复时图片在前、文字在后")
        XCTAssertEqual(restored?.content, "说明", "图片不算文字内容")
        XCTAssertTrue(restored?.hasGeneratedImage ?? false)
        XCTAssertFalse(restored?.hasImage ?? true, "恢复的是生成结果图片，不是输入图片")
    }

    func testImageOnlyMessageSurvivesRestore() {
        let image = makeImage(named: "only.png")
        let item = makeStored(text: "", generatedImageFile: "only.png")
        let restored = ConversationArchive.restoredMessages(from: [item], imageLookup: { _ in image }).first
        XCTAssertEqual(restored?.parts, [.generatedImage(image)])
        XCTAssertEqual(restored?.content, "")
    }

    func testMissingGeneratedImageIsDroppedButTextSurvives() {
        let withText = makeStored(text: "说明", generatedImageFile: "missing.png")
        let restored = ConversationArchive.restoredMessages(from: [withText], imageLookup: { _ in nil }).first
        XCTAssertEqual(restored?.parts, [.text("说明")], "图片文件丢失时丢图保文")
        XCTAssertFalse(restored?.hasGeneratedImage ?? true)

        let imageOnly = makeStored(text: "", generatedImageFile: "missing.png")
        XCTAssertTrue(
            ConversationArchive.restoredMessages(from: [imageOnly], imageLookup: { _ in nil }).isEmpty,
            "只剩一张丢失的图片时这条消息整体丢弃"
        )
    }

    func testStoredImageFileNameIsPassedToLookup() {
        var requested: [String] = []
        let image = makeImage(named: "answer.png")
        let item = makeStored(text: "说明", generatedImageFile: "answer.png")
        let restored = ConversationArchive.restoredMessages(from: [item], imageLookup: { name in
            requested.append(name)
            return image
        }).first
        XCTAssertEqual(requested, ["answer.png"])
        XCTAssertEqual(restored?.parts.first, .generatedImage(image))
    }

    // MARK: - 辅助

    private func makeStored(
        role: String = "assistant",
        text: String,
        hidden: Bool = false,
        transformSource: String? = nil,
        transformActionId: String? = nil,
        transformState: ConversationStore.StoredTransformState? = nil,
        incomplete: Bool? = nil,
        generatedImageFile: String? = nil
    ) -> ConversationStore.StoredMessage {
        ConversationStore.StoredMessage(
            role: role,
            text: text,
            hidden: hidden,
            transformSource: transformSource,
            transformActionId: transformActionId,
            transformState: transformState,
            incomplete: incomplete,
            generatedImageFile: generatedImageFile
        )
    }

    private func makeImage(named name: String) -> GeneratedImage {
        GeneratedImage(
            fileURL: URL(fileURLWithPath: "/tmp/\(name)"),
            width: 4,
            height: 6,
            byteCount: 12
        )
    }
}
