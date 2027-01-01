import Foundation

/// Keep the original transcript for recovery. This narrower reference only resolves
/// unambiguous spoken edits, so verification won't demand a number the user retracted.
enum VoicePolishSource {
    // A bare "改成" can describe a change someone wants made, not a verbal correction.
    // Only accept an explicit retraction between values of the same kind.
    private static let value = #"[0-9零〇一二两三四五六七八九十百千万亿]+(?:[.点][0-9零一二三四五六七八九]+)?"#
    private static let period = #"(?:凌晨|早上|上午|中午|下午|晚上)"#
    private static let clock = #"[0-9零〇一二两三四五六七八九十]{1,3}点(?:半|[0-9零〇一二两三四五六七八九十]{1,3}分)?"#
    private static let week = #"(?:上上|下下|上|下|这|本)(?:个)?"#
    private static let day = #"(?:周|星期|礼拜)[一二三四五六日天]"#
    private static let correction = #"[，,、 ]*?(?:不对[，, ]*(?:应该是|我是说|改成|是)?|说错了[，, ]*(?:应该是|是)?|口误[，, ]*(?:应该是|是)?)[，, ]*"#
    private static let leadingFillers = #"^(?:(?:呃+|额+|嗯+|那个|就是|然后那个|我想说的是)[，,、 ]+)+"#
    private static let replies: Set<String> = [
        "好", "好的", "好的好的", "明白", "明白了", "收到", "收到了", "知道了", "可以",
        "没问题", "没关系", "不用了", "不行", "不可以", "谢谢", "谢谢你", "辛苦了",
        "我到了", "我知道了", "我明白了", "我看一下", "我先看一下", "稍等", "稍等一下",
        "我马上到", "我马上来", "回头聊", "一会儿见", "明天见", "再见", "晚安"
    ]

    static func baseline(_ raw: String, level: VoicePolishLevel, terms: [String]) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.rangeOfCharacter(from: CharacterSet(charactersIn: "“”「」『』‘’\"\u{60}<>/")) == nil else { return text }
        var result = text.replacingOccurrences(of: leadingFillers, with: "", options: .regularExpression)
        if level != .light, ["不对", "说错了", "口误"].contains(where: result.contains) {
            let prefix = #"(?<![A-Za-z0-9零〇一二两三四五六七八九十百千万亿.:%+\-])"#
            let suffix = #"(?![0-9.分秒半])"#
            // If only the hour was corrected, keep the original daypart.
            let explicitPeriod = "(?:" + period + ")?" + clock + correction + "(" + period + clock + ")"
            let explicitWeek = "(?:" + week + ")?" + day + correction + "(" + week + day + ")"
            for expression in [
                explicitPeriod, clock + correction + "(" + clock + ")",
                explicitWeek, day + correction + "(" + day + ")"
            ] {
                result = result.replacingOccurrences(of: prefix + expression + suffix, with: "$1", options: .regularExpression)
            }
            let quantity = prefix + value + #"(万元|亿元|元|块钱|份|人|个|台|件|天|小时|分钟|公斤|公里|%)"# +
                correction + "(" + value + #")\1"# + suffix
            result = result.replacingOccurrences(of: quantity, with: "$2$1", options: .regularExpression)
        }
        guard !result.isEmpty, result.contains(where: { $0.isLetter || $0.isNumber }),
              !terms.contains(where: { !$0.isEmpty && text.localizedCaseInsensitiveContains($0) && !result.localizedCaseInsensitiveContains($0) })
        else { return text }
        return result
    }

    /// Exact, common acknowledgements need neither a model call nor an extra round trip.
    /// Never guess from sentence length or skip a question, a custom term or formal styling.
    static func localReply(_ raw: String, context: VoicePolishContext) -> String? {
        guard context.level != .formal, context.terms.isEmpty, raw.count <= 26 else { return nil }
        let text = baseline(raw, level: context.level, terms: context.terms)
        let mark = text.last.flatMap { "。！!".contains($0) ? String($0) : nil }
        let reply = mark == nil ? text : String(text.dropLast())
        guard replies.contains(reply) else { return nil }
        let sentence = reply == "好的好的" && context.level == .standard ? "好的" : reply
        let candidate = sentence + (mark ?? "")
        guard VoicePolishGuard.inspect(raw: raw, polished: candidate, level: context.level, terms: context.terms).passed else { return nil }
        return candidate
    }

    /// Strip a formatting label only if it wasn't dictated. Everything after it
    /// must still pass the normal content checks, including on a repair.
    static func draft(_ value: String, raw: String) -> String {
        let body = value.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["整理结果：", "整理后：", "整理后的文本：", "整理后的文字："] {
            if body.hasPrefix(prefix), !raw.contains(prefix) {
                return String(body.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return body
    }
}
