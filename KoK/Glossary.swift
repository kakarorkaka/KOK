//
//  Glossary.swift
//  KoK
//
//  术语表块：把「个人词典」里的词带进翻译 / 对话 / 总结 / 润色 / 整页 OCR 的系统提示词，
//  让同一个专有名词在所有入口保持一致的写法。
//
//  所有筛选只在本机完成，不把词典交给模型来挑选相关术语。
//

import Foundation

enum Glossary {
    /// 先匹配再限量，避免排在起步词后的个人词条永远进不了提示词。
    /// 保留词典里的大小写。中日韩文本不强制空格；英文缩写不能命中更长的标识符。
    static func matchingTerms(in text: String, terms: [String], limit: Int) -> [String] {
        guard !text.isEmpty, limit > 0 else { return [] }
        var matches: [String] = []
        for term in terms where !term.isEmpty && !term.contains(where: \.isNewline) {
            var start = text.startIndex
            while start < text.endIndex,
                  let range = text.range(of: term, options: .caseInsensitive, range: start..<text.endIndex) {
                let left = range.lowerBound
                let right = range.upperBound
                guard left < right else { break }
                let joinsLeft = left > text.startIndex && isIdentifier(text[left])
                    && isIdentifier(text[text.index(before: left)])
                let joinsRight = right < text.endIndex && isIdentifier(text[right])
                    && isIdentifier(text[text.index(before: right)])
                if !joinsLeft && !joinsRight {
                    matches.append(term)
                    if matches.count == limit { return matches }
                    break
                }
                start = text.index(after: left)
            }
        }
        return matches
    }

    private static func isIdentifier(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber || c == "_")
    }

    /// 术语表块。措辞刻意强调「原样保留」，避免模型把专有名词意译掉。
    static func promptBlock(terms: [String]) -> String {
        let cleaned = terms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return "" }
        return """
        术语表（原文或回答里出现下列专有名词时，必须原样保留它们的写法，不要意译、替换或改写）：
        \(cleaned.joined(separator: "、"))
        """
    }

    /// 追加到已有系统提示词后面；没有术语时原样返回。
    static func appending(to prompt: String, terms: [String]) -> String {
        let block = promptBlock(terms: terms)
        guard !block.isEmpty else { return prompt }
        let base = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? block : base + "\n\n" + block
    }
}
