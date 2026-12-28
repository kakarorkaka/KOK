import XCTest

@MainActor
final class ConversationContextBuilderTests: XCTestCase {
    private var config: EngineConfig {
        EngineConfig(id: UUID(), name: "Mock", type: .openAICompatible,
                     apiURL: "https://example.invalid/chat", apiKey: "", modelName: "mock", isEnabled: true)
    }

    func testEngineChangeDoesNotResendOldTurnsEvenWhenReturning() {
        var builder = ConversationContextBuilder()
        let first = config
        var second = first
        second.apiURL = "https://other.invalid/chat"
        var history: [ChatMessage] = []
        for service in [first, second, first] {
            let q = ChatMessage(role: .user, content: "question")
            history.append(q)
            builder.beginTurn(q, using: service, startsTopic: false, limit: 20)
            XCTAssertEqual(builder.conversation(in: history, limit: 20), [q])
            history.append(ChatMessage(role: .assistant, content: "answer"))
        }
    }

    func testRetriesAreIdempotentAndHistoryKeepsWholePairs() {
        var builder = ConversationContextBuilder()
        let service = config
        var history: [ChatMessage] = []
        for n in 1...5 {
            let q = ChatMessage(role: .user, content: "q\(n)")
            history.append(q)
            for _ in 1...2 { builder.beginTurn(q, using: service, startsTopic: false, limit: 4) }
            let messages = builder.conversation(in: history, limit: 4)
            XCTAssertEqual(messages, Array(history.suffix(3)))
            history.append(ChatMessage(role: .assistant, content: "a\(n)"))
        }
    }

    func testIncompleteOrMissingAnswerCannotBeReplayed() {
        let q1 = ChatMessage(role: .user, content: "failed")
        let q2 = ChatMessage(role: .user, content: "current")
        let partial = ChatMessage(role: .assistant, parts: [.text("partial")], incomplete: true)
        let service = config
        var builder = ConversationContextBuilder()
        for question in [q1, q2] { builder.beginTurn(question, using: service, startsTopic: false, limit: 20) }
        XCTAssertEqual(builder.conversation(in: [q1, partial, q2], limit: 20), [q2])
        XCTAssertEqual(builder.conversation(in: [q1, q2], limit: 20), [q2])
    }

    func testLongFollowUpAlwaysIncludesBothLanguagesWithinBudget() throws {
        let limit = SelectionProvider.maxTextLength
        let long = String(repeating: "人", count: limit)
        for (source, result) in [(long, "answer"), ("source", long), (long, long)] {
            let capture = ConversationContextBuilder.followUp(source: source, result: result, title: "译文")
            let text = try XCTUnwrap(capture.text)
            XCTAssertTrue(capture.truncated)
            XCTAssertEqual(text.count, limit)
            XCTAssertTrue(text.hasPrefix("【原文】\n" + String(source.prefix(3))))
            XCTAssertTrue(text.contains("【译文】\n" + String(result.prefix(3))))
        }
    }
}
