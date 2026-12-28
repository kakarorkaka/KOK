import Foundation

/// The timeline is a local record, not permission to resend it. Keep only the IDs
/// of turns issued in this chat segment, in memory and scoped to the exact engine.
struct ConversationContextBuilder {
    private var engine: EngineConfig?
    private var questionIDs: [UUID] = []

    mutating func beginTurn(_ question: ChatMessage, using config: EngineConfig, startsTopic: Bool, limit: Int) {
        if startsTopic || engine != config { questionIDs.removeAll() }
        engine = config
        if questionIDs.last != question.id { questionIDs.append(question.id) }
        let excess = questionIDs.count - max(1, (limit + 1) / 2)
        if excess > 0 { questionIDs.removeFirst(excess) }
    }

    /// Only complete user/assistant pairs preceding this question are eligible.
    /// Stop at an unrelated turn, restored archive, transform, or failed response.
    func conversation(in timeline: [ChatMessage], limit: Int) -> [ChatMessage] {
        guard let question = timeline.last, question.role == .user, !question.hidden,
              !question.incomplete, limit > 0 else { return [] }
        var reversed = [question]
        guard questionIDs.last == question.id else { return reversed }
        var index = timeline.count - 1
        for id in questionIDs.dropLast().reversed() {
            guard index >= 2, reversed.count + 2 <= limit else { break }
            let answer = timeline[index - 1]
            let previous = timeline[index - 2]
            guard answer.role == .assistant, answer.transformSource == nil,
                  !answer.hidden, answer.canCopyContent, answer.transformState == nil,
                  previous.id == id, previous.role == .user, !previous.hidden, !previous.incomplete else { break }
            reversed.append(answer)
            reversed.append(previous)
            index -= 2
        }
        return reversed.reversed()
    }

    /// The same capture is used for the preview chip and the actual question.
    /// When selection size is capped, keep both texts, lending unused space to the longer one.
    static func followUp(source: String, result: String, title: String) -> SelectionProvider.Capture {
        let heading = "【原文】\n"
        let separator = "\n\n【\(title)】\n"
        let budget = SelectionProvider.maxTextLength - heading.count - separator.count
        let sourceCount = source.count, resultCount = result.count
        let truncated = sourceCount + resultCount > budget
        let left = min(sourceCount, max(budget / 2, budget - resultCount))
        let text = heading + String(source.prefix(left)) + separator + String(result.prefix(budget - left))
        return SelectionProvider.Capture(text: text, truncated: truncated,
            label: truncated ? "原文与\(title)（已截断）" : "原文与\(title)")
    }
}
