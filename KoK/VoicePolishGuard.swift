//
//  VoicePolishGuard.swift
//  KoK
//
//  语音整理结果的本地保真校验。
//
//  整理力度越大，模型改写越多；这里在结果插入前检查最容易丢的事实：
//  数字、URL/邮箱、技术词、用户词典、语言和整体长度。校验不通过时，
//  调用方会带反馈重写一次；仍不通过就退回原始转写，而不是把不可靠的
//  改写结果插进用户的光标。
//

import Foundation

enum VoicePolishViolation: Equatable {
    case empty
    case missingProtectedToken(String)
    case addedTechnicalToken(String)
    case addedProtectedToken(String)
    case changedNegation
    case changedOption
    case languageMismatch
    case tooShort
    case tooLong

    var repairDescription: String {
        switch self {
        case .empty:
            return "整理结果为空"
        case .missingProtectedToken(let token):
            return "必须保留的内容“\(token)”在整理稿中丢失或被改写"
        case .addedTechnicalToken(let token):
            return "整理稿新增了原文没有的技术词“\(token)”"
        case .addedProtectedToken(let token):
            return "整理稿新增了原文没有的内容“\(token)”"
        case .changedNegation:
            return "请保留原文中的否定、禁止要求及其针对的事项"
        case .changedOption:
            return "请逐字保留命令行选项，包括前面的双连字符，不添加选项"
        case .languageMismatch:
            return "整理稿没有保持原文语言"
        case .tooShort:
            return "整理稿比原文短太多，可能漏掉了内容"
        case .tooLong:
            return "整理稿比原文长太多，可能加入了原文没有的内容"
        }
    }
}

struct VoicePolishGuardResult: Equatable {
    let violations: [VoicePolishViolation]

    var passed: Bool { violations.isEmpty }

    var summary: String {
        violations.map(\.repairDescription).joined(separator: "；")
    }
}

enum VoicePolishGuard {
    static func inspect(
        raw: String,
        polished: String,
        level: VoicePolishLevel,
        terms: [String] = []
    ) -> VoicePolishGuardResult {
        let output = polished.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else {
            return VoicePolishGuardResult(violations: [.empty])
        }

        let raw = VoicePolishSource.baseline(raw, level: level, terms: terms)
        guard !raw.isEmpty else { return VoicePolishGuardResult(violations: [.empty]) }
        if raw == output { return VoicePolishGuardResult(violations: []) }
        var violations: [VoicePolishViolation] = []

        if let wrapper = matches(answerPattern, in: output).first,
           matches(answerPattern, in: raw).isEmpty {
            violations.append(.addedProtectedToken(wrapper))
        }
        if changedNegation(raw, output) {
            violations.append(.changedNegation)
        }
        if matches(optionPattern, in: raw) != matches(optionPattern, in: output) {
            violations.append(.changedOption)
        }
        // 既核对遗漏，也核对新增或互换的金额、时间。列表序号不能补足丢失的数字。
        let sourceFacts = facts(raw)
        let outputFacts = facts(output)
        if sourceFacts != outputFacts {
            let index = zip(sourceFacts, outputFacts).prefix(while: { $0 == $1 }).count
            if index < sourceFacts.count { violations.append(.missingProtectedToken(sourceFacts[index])) }
            if index < outputFacts.count { violations.append(.addedProtectedToken(outputFacts[index])) }
        }

        // 只允许本句确实命中的词典写法。避免仅因两个标识符相近，
        // 就把缺少的术语当成一次正确的拼写修正。
        let matched = Glossary.matchingDictationTerms(in: raw, terms: terms, limit: terms.count)
        let retained = Set(Glossary.matchingDictationTerms(in: output, terms: matched, limit: matched.count))
        for term in matched where !retained.contains(term) {
            appendIfNeeded(.missingProtectedToken(term), to: &violations)
        }
        for token in protectedTokens(in: raw) {
            guard !containsProtected(token, in: output) else { continue }
            // 允许词典确认的大小写，例如 FN → Fn。
            if retained.contains(where: { $0.caseInsensitiveCompare(token) == .orderedSame && output.contains($0) }) { continue }
            appendIfNeeded(.missingProtectedToken(token), to: &violations)
        }

        let allowed = Set(matches(latinTokenPattern, in: raw).map { $0.lowercased() })
        for token in technicalTokens(in: output) {
            if allowed.contains(token.lowercased()) || retained.contains(token) { continue }
            appendIfNeeded(.addedTechnicalToken(token), to: &violations)
        }

        let addresses = Set(urls(in: raw) + emails(in: raw))
        for token in urls(in: output) + emails(in: output) {
            if addresses.contains(token) { continue }
            appendIfNeeded(.addedProtectedToken(token), to: &violations)
        }

        if languageMismatch(raw: raw, output: output) {
            appendIfNeeded(.languageMismatch, to: &violations)
        }

        let rawContentCount = contentCount(raw)
        let outputContentCount = contentCount(output)
        if rawContentCount > 0 && outputContentCount == 0 {
            violations.append(.empty)
        } else if rawContentCount >= 6, outputContentCount > 0 {
            let ratio = Double(outputContentCount) / Double(rawContentCount)
            let bounds: (min: Double, max: Double)
            switch level {
            case .light:
                bounds = (0.60, 1.30)
            case .standard:
                bounds = (0.35, 1.60)
            case .formal:
                bounds = (0.35, 1.80)
            }
            if ratio < bounds.min {
                appendIfNeeded(.tooShort, to: &violations)
            } else if ratio > bounds.max {
                appendIfNeeded(.tooLong, to: &violations)
            }
        } else if rawContentCount > 0 && outputContentCount > max(8, rawContentCount * 2) {
            violations.append(.tooLong)
        }

        return VoicePolishGuardResult(violations: violations)
    }

    // MARK: - 抽取

    private static let urlPattern = #"https?://[^\s<>"'，。；、）】》]+"#
    private static let emailPattern = #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#
    private static let answerPattern = #"(?i)^\s*(?:(?:好的|当然可以|没问题)[，,。！!\s]*)?(?:"#
        + #"整理(?:后(?:的(?:文字|内容|文本))?|结果|如下)\s*[:：]|以下是(?:您|你|整理|润色|修改|根据)"#
        + #"|我(?:已经|已)(?:帮|为)你|作为(?:一个)?\s*AI|请(?:提供|输入)需要整理|<think>|<口述原文>"#
        + #"|(?:here(?:'s| is)|sure,? here is) (?:your|the) (?:edited|polished|cleaned))"#
    // 「能不能」「要不要」是疑问，「分别」「特别」里的「别」也不表示禁止。
    private static let negationPattern = #"(?i)(?:(?<!要)不要|不得(?!不)|(?<!能)不能|不许|不准|(?<!可)不可|禁止|严禁|请勿|勿"#
        + #"|(?<!有)没(?:有)?|未(?=曾|能|收到|完成|确定|通过|确认|发布|定|解决|同意|开始|看到)"#
        + #"|不(?=[会用需应想去发删提推改动部执覆上下传停做开行是再接付收买卖给交跑]|同意|支持|承诺|迟到|建议|允许|确定)"#
        + #"|(?<![特分区个识性级类告差判鉴])别(?=[再去把发删提推改动部执覆上下传停用迟忘急买卖给交做开付说等直先随让回着跑]|承诺)"#
        + #"|(?<![a-z])(?:no|not|never|cannot|[a-z]+n['’]t)(?![a-z]))"#
    private static let negatedActionPattern = negationPattern
        + #"\s*(?:再|直接|提前|马上|先|随便|随意|擅自)?(?:跑|做)?"#
        + #"(发布|上传|下载|提交|部署|上线|付款|删除|推送|测试|运行|发送|publish|delete|upload|push|deploy|send|commit|pay|run|test)"#
    private static let optionPattern = #"--[A-Za-z][A-Za-z0-9_-]*(?:=[A-Za-z0-9_./-]+)?"#
    private static let latinTokenPattern = #"[A-Za-z][A-Za-z0-9]*(?:[._/@:+\-][A-Za-z0-9]+)*"#
    private static let chineseDigit = #"[零〇一二两三四五六七八九十百千万亿]"#
    private static let chineseDigits = chineseDigit + #"{1,16}?"#
    private static let fraction = #"点[零〇一二三四五六七八九]+"#
    private static let calendarDay = #"(?:上上|下下|上|下|本)?周[一二三四五六日]|今天|明天|后天|昨天"#
    private static let measurement = #"(?:万元|亿元|元|美元|欧元|块钱|个月|小时|分钟|秒钟|秒|天|公斤|千克|米|公里)"#
    private static let classifier = #"[个人家种条包张位]"#
    private static let unit = measurement + #"|[年月日号时次份页台套笔楼件]|周(?![一二三四五六日])|分(?!之)|个?工作日"#
    // “第三周五开会”里的“三”是序号，“周一三点”里的“一”是星期。不能和相邻数字合并。
    // “一个”常作口语限定词，整理为“这个”或省去都合理。数量大于一时需要核对。
    private static let chineseNumberPattern = #"(?<=百分之)"# + chineseDigits + "(?:" + fraction + ")?(?!" + chineseDigit + ")"
        + #"|(?<!周)"# + chineseDigits + fraction + "(?=" + measurement + ")"
        + #"|(?<!周)(?!一点(?:点|事)|(?<=有)一点)"# + chineseDigits + "(?=点|" + unit + ")"
        + #"|(?<!周)(?<!第)(?!一个)"# + chineseDigits + "(?=" + classifier + ")"
    private static let numberPattern = calendarDay + #"|上午|下午|中午|晚上|凌晨|早上|(?:上上|下下|上|下|本)周|去年|今年|明年"#
        + #"|[+\-−]?\d+(?:[.:：/]\d+|,\d{3}(?!\d))*(?:\h*(?:"# + unit + "|" + classifier + "|%))?"
    private static let listMarker = #"(?m)^\h*(\d{1,2})[.、)）](?!\d)\h*(?=\S)"#
    // 听写收尾在主线程执行，抽取模式复用同一份已编译的表达式。
    private static let patterns: [String: NSRegularExpression] = {
        var all: [String: NSRegularExpression] = [:]
        for pattern in [answerPattern, negationPattern, negatedActionPattern, listMarker, chineseNumberPattern,
                        numberPattern, calendarDay, optionPattern, latinTokenPattern, urlPattern, emailPattern, backtickCodePattern] {
            all[pattern] = try? NSRegularExpression(pattern: pattern)
        }
        return all
    }()
    private static let chineseNumbers: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.numberStyle = .spellOut
        return f
    }()

    private static func changedNegation(_ raw: String, _ output: String) -> Bool {
        // “是不是”“会不会”所在的句子改成“是否”时，不应要求重写。
        func statement(_ text: String) -> String {
            guard text.contains("不") else { return text }
            return text.replacingOccurrences(of: #"([是会行需能可要用想去发改做买卖])不\1"#, with: "$1", options: .regularExpression)
        }
        let raw = statement(raw)
        let output = statement(output)
        let count = matches(negationPattern, in: raw).count
        guard count == matches(negationPattern, in: output).count else { return true }
        guard count > 0 else { return false }
        // 避免仅比较否定次数，漏掉「跑测试，不发布 → 不跑测试，发布」。
        // 只核对两边都出现的动词，允许「不要删除 → 请勿移除」等同义改写。
        let before = Set(captureGroup(negatedActionPattern, in: raw.lowercased()))
        let after = Set(captureGroup(negatedActionPattern, in: output.lowercased()))
        guard !before.isEmpty, !after.isEmpty else { return false }
        return before.symmetricDifference(after).contains {
            containsIgnoringCase(raw, $0) && containsIgnoringCase(output, $0)
        }
    }

    /// 只对校验副本做等值转换。避免把姓名、成语中的汉字当作数量。
    private static func facts(_ text: String) -> [String] {
        var normalized = text.replacingOccurrences(of: "星期", with: "周")
            .replacingOccurrences(of: "礼拜", with: "周")
            .replacingOccurrences(of: "个周", with: "周")
            .replacingOccurrences(of: "这周", with: "本周")
            .replacingOccurrences(of: "周天", with: "周日")
            .replacingOccurrences(of: "明日", with: "明天")
            .replacingOccurrences(of: "明早", with: "明天早上")
            .replacingOccurrences(of: "明晚", with: "明天晚上")
            .replacingOccurrences(of: "今晚", with: "今天晚上")
            .replacingOccurrences(of: "％", with: "%")
        let indices = captureGroup(listMarker, in: text).compactMap(Int.init)
        if indices.count > 1 && indices == Array(1...indices.count) {
            normalized = normalized.replacingOccurrences(of: listMarker, with: "", options: .regularExpression)
        }
        let ns = normalized as NSString
        if let regex = patterns[chineseNumberPattern] {
            let values = regex.matches(in: normalized, range: NSRange(location: 0, length: ns.length))
            let result = NSMutableString(string: normalized)
            for match in values.reversed() {
                let value = ns.substring(with: match.range)
                if let number = chineseNumbers.number(from: value) {
                    result.replaceCharacters(in: match.range, with: number.stringValue)
                }
            }
            normalized = result as String
        }
        normalized = normalized
            .replacingOccurrences(of: #"(\d+)\h*[点时]半"#, with: "$1:30", options: .regularExpression)
            .replacingOccurrences(of: #"(\d+)\h*[点时]\h*(\d+)分"#, with: "$1:$2", options: .regularExpression)
            .replacingOccurrences(of: #"(\d+):(\d)(?!\d)"#, with: "$1:0$2", options: .regularExpression)
            .replacingOccurrences(of: #"(\d+)\h*点钟?"#, with: "$1:00", options: .regularExpression)
            .replacingOccurrences(of: #"百分之(\d+(?:\.\d+)?)"#, with: "$1%", options: .regularExpression)
            .replacingOccurrences(of: #"(\d+)\h*个工作日"#, with: "$1工作日", options: .regularExpression)
        // “周五再看反馈，周五看完再决定”可以合并重复日期，不能合并两笔同额付款。
        var result: [String] = []
        for match in matches(numberPattern, in: normalized) {
            let fact = match.filter { !$0.isWhitespace && $0 != "," }.replacingOccurrences(of: "：", with: ":")
            if result.last == fact, !matches(calendarDay, in: fact).isEmpty { continue }
            result.append(fact)
        }
        return result
    }
    private static let backtickCodePattern = #"`([^`]+)`"#

    private static func protectedTokens(in raw: String) -> [String] {
        var tokens: [String] = []

        tokens.append(contentsOf: urls(in: raw))
        tokens.append(contentsOf: emails(in: raw))
        tokens.append(contentsOf: technicalTokens(in: raw))
        tokens.append(contentsOf: captureGroup(backtickCodePattern, in: raw))

        var seen = Set<String>()
        return tokens.filter { token in
            let key = token.lowercased()
            guard !key.isEmpty, seen.insert(key).inserted else { return false }
            return true
        }
    }

    private static func technicalTokens(in text: String) -> [String] {
        matches(latinTokenPattern, in: text).filter(looksTechnical)
    }

    nonisolated private static func looksTechnical(_ token: String) -> Bool {
        if token.contains(where: \.isNumber) { return true }
        if token.contains(where: { "._/@:+-".contains($0) }) { return true }

        let letters = token.filter(\.isLetter)
        if letters.count >= 2, letters == letters.uppercased() { return true }

        var previous: Character?
        for character in token {
            if let previous, previous.isLowercase, character.isUppercase {
                return true
            }
            previous = character
        }
        return false
    }

    private static func urls(in text: String) -> [String] {
        matches(urlPattern, in: text).map { value in
            value.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)]}"))
        }
    }

    private static func emails(in text: String) -> [String] {
        matches(emailPattern, in: text)
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = patterns[pattern] else { return [] }
        let nsText = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
            .map { nsText.substring(with: $0.range) }
    }

    private static func captureGroup(_ pattern: String, in text: String) -> [String] {
        guard let regex = patterns[pattern] else { return [] }
        let nsText = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
            .compactMap { match in
                guard match.numberOfRanges > 1 else { return nil }
                let range = match.range(at: 1)
                guard range.location != NSNotFound else { return nil }
                return nsText.substring(with: range)
            }
    }

    // MARK: - 比对

    private static func containsProtected(_ token: String, in text: String) -> Bool {
        // 驼峰标识符、命令参数及地址的大小写可能影响含义。
        if looksTechnical(token) { return text.contains(token) }
        return containsIgnoringCase(text, token)
    }

    private static func containsIgnoringCase(_ haystack: String, _ needle: String) -> Bool {
        guard !needle.isEmpty else { return true }
        return haystack.range(of: needle, options: .caseInsensitive) != nil
    }

    private static func appendIfNeeded(_ violation: VoicePolishViolation, to list: inout [VoicePolishViolation]) {
        guard !list.contains(violation) else { return }
        list.append(violation)
    }

    // MARK: - 语言与长度

    private static func languageMismatch(raw: String, output: String) -> Bool {
        let rawCJK = cjkCount(raw)
        let rawLatin = latinLetterCount(raw)
        let outputCJK = cjkCount(output)
        let outputLatin = latinLetterCount(output)

        // 短句也不能悄悄被翻译。纯数字的等值格式化由 facts 校验。
        if rawCJK > 0, rawLatin == 0, outputCJK == 0, outputLatin > 0 { return true }
        if rawLatin > 0, rawCJK == 0, outputLatin == 0, outputCJK > 0 { return true }
        if rawCJK >= 4, rawCJK >= rawLatin {
            let minimumCJK = max(2, Int(Double(rawCJK) * 0.45))
            if outputCJK < minimumCJK && outputLatin > rawLatin { return true }
            if outputLatin > max(20, rawLatin * 4 + 10) { return true }
        } else if rawLatin >= 8, rawLatin > rawCJK * 2 {
            let minimumLatin = max(4, Int(Double(rawLatin) * 0.40))
            if outputLatin < minimumLatin { return true }
            if outputCJK > 10, outputCJK > rawCJK * 2 + 5 { return true }
        }
        return false
    }

    private static func cjkCount(_ text: String) -> Int {
        text.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
                return true
            default:
                return false
            }
        }.count
    }

    private static func latinLetterCount(_ text: String) -> Int {
        text.unicodeScalars.filter { scalar in
            (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
        }.count
    }

    private static func contentCount(_ text: String) -> Int {
        text.reduce(into: 0) { count, character in
            if character.isLetter || character.isNumber {
                count += 1
            }
        }
    }
}
