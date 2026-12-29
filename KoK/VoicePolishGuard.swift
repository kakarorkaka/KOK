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
            return "整理稿新增了原文没有的链接或地址“\(token)”"
        case .changedNegation:
            return "请保留原文中的否定与禁止要求，不增删否定词"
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

        var violations: [VoicePolishViolation] = []

        // 只作保守筛查，不推断语义。允许「不要 → 请勿」「don't → do not」。
        if matches(negationPattern, in: raw).count != matches(negationPattern, in: output).count {
            violations.append(.changedNegation)
        }
        if matches(optionPattern, in: raw) != matches(optionPattern, in: output) {
            violations.append(.changedOption)
        }
        // 必须按完整数值及出现次数核对，不能把 30 当成 3；允许给清单新增序号。
        var remaining = Dictionary(grouping: matches(numberPattern, in: output), by: { $0 }).mapValues(\.count)
        for number in matches(numberPattern, in: raw) {
            if remaining[number, default: 0] == 0 {
                appendIfNeeded(.missingProtectedToken(number), to: &violations)
            } else {
                remaining[number, default: 0] -= 1
            }
        }

        for token in protectedTokens(in: raw, terms: terms) {
            guard !containsProtected(token, in: output) else { continue }
            if dictionaryAllowsReplacement(token: token, terms: terms, output: output) { continue }
            appendIfNeeded(.missingProtectedToken(token), to: &violations)
        }

        let rawLower = raw.lowercased()
        let termLowers = terms.map { $0.lowercased() }
        for token in technicalTokens(in: output) {
            let lower = token.lowercased()
            if rawLower.contains(lower) || termLowers.contains(where: { $0.contains(lower) }) { continue }
            appendIfNeeded(.addedTechnicalToken(token), to: &violations)
        }

        for token in urls(in: output) + emails(in: output) {
            if containsIgnoringCase(raw, token) { continue }
            appendIfNeeded(.addedProtectedToken(token), to: &violations)
        }

        if languageMismatch(raw: raw, output: output) {
            appendIfNeeded(.languageMismatch, to: &violations)
        }

        let rawContentCount = contentCount(raw)
        let outputContentCount = contentCount(output)
        if rawContentCount >= 6, outputContentCount > 0 {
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
        }

        return VoicePolishGuardResult(violations: violations)
    }

    // MARK: - 抽取

    private static let urlPattern = #"https?://[^\s<>"'，。；、）】》]+"#
    private static let emailPattern = #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#
    private static let numberPattern = #"\d+(?:[.,:：/]\d+)*"#
    private static let negationPattern = #"(?i)不要|不得|不能|不许|不准|不可|禁止|严禁|请勿|勿|别(?=再|去|把|发|删|提|推|改|动|部|执|覆|上|下|传|停|用)|(?<![a-z])(?:not|never|cannot|[a-z]+n['’]t)(?![a-z])"#
    private static let optionPattern = #"--[A-Za-z][A-Za-z0-9_-]*(?:=[A-Za-z0-9_./-]+)?"#
    private static let latinTokenPattern = #"[A-Za-z][A-Za-z0-9]*(?:[._/@:+\-][A-Za-z0-9]+)*"#
    private static let backtickCodePattern = #"`([^`]+)`"#

    private static func protectedTokens(in raw: String, terms: [String]) -> [String] {
        var tokens: [String] = []

        tokens.append(contentsOf: urls(in: raw))
        tokens.append(contentsOf: emails(in: raw))
        tokens.append(contentsOf: technicalTokens(in: raw))
        tokens.append(contentsOf: captureGroup(backtickCodePattern, in: raw))

        for term in terms {
            if containsIgnoringCase(raw, term) {
                tokens.append(term)
            }
        }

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

    /// 词典里的拼写本身就是用户确认过的纠错；原文里的技术词如果与
    /// 输出中的某个词典词只差一两个字符，就把它视为修正而不是丢词。
    private static func dictionaryAllowsReplacement(
        token: String,
        terms: [String],
        output: String
    ) -> Bool {
        guard looksTechnical(token) else { return false }
        let normalizedToken = normalizedForComparison(token)
        guard normalizedToken.count >= 3 else { return false }

        return terms.contains { term in
            guard containsIgnoringCase(output, term) else { return false }
            let normalizedTerm = normalizedForComparison(term)
            guard !normalizedTerm.isEmpty else { return false }
            let shortest = min(normalizedToken.count, normalizedTerm.count)
            let allowedDistance = max(1, min(2, shortest / 4))
            if editDistance(normalizedToken, normalizedTerm) <= allowedDistance {
                return true
            }
            // 缩写/听漏后缀：APIK → API Key。
            if shortest >= 3,
               normalizedToken.hasPrefix(normalizedTerm) || normalizedTerm.hasPrefix(normalizedToken),
               abs(normalizedToken.count - normalizedTerm.count) <= 3 {
                return true
            }
            return false
        }
    }

    private static func normalizedForComparison(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        guard !left.isEmpty else { return right.count }
        guard !right.isEmpty else { return left.count }

        var previous = Array(0...right.count)
        var current = Array(repeating: 0, count: right.count + 1)
        for i in 1...left.count {
            current[0] = i
            for j in 1...right.count {
                let cost = left[i - 1] == right[j - 1] ? 0 : 1
                current[j] = min(
                    previous[j] + 1,
                    current[j - 1] + 1,
                    previous[j - 1] + cost
                )
            }
            previous = current
        }
        return previous[right.count]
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
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsText = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
            .map { nsText.substring(with: $0.range) }
    }

    private static func captureGroup(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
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
        if text.contains(token) { return true }
        // 纯字母/中文词不区分大小写；数字、URL、带分隔符的标识符必须完全一致。
        let caseFoldable = !token.contains(where: { $0.isNumber || ":/@._-".contains($0) })
        return caseFoldable && containsIgnoringCase(text, token)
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

        if rawCJK >= 4, rawCJK >= rawLatin {
            let minimumCJK = max(2, Int(Double(rawCJK) * 0.45))
            if outputCJK < minimumCJK { return true }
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
