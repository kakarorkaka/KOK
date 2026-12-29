//
//  PersonalSearch.swift
//  KoK
//
//  历史与词典的本机即时搜索：只处理内存中的文字，不落盘、不改写数据。
//

import Foundation

/// 个人页的历史 / 词典搜索规则。
///
/// 查询按空白拆成多个关键词，所有关键词都需命中（AND），顺序无关。
/// 比对前统一兼容字形、大小写、变音符号与全半角；结果始终保留数据源原顺序。
enum PersonalSearch {
    private static let locale = Locale(identifier: "en_US_POSIX")

    /// 兼容字形 + 大小写 / 变音符号 / 全半角折叠，查询和数据使用同一套规则。
    static func normalized(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: locale
            )
    }

    /// 空格、换行和全角空格均视为分隔符；重复关键词只匹配一次。
    static func tokens(in query: String) -> [String] {
        var seen = Set<String>()
        return normalized(query)
            .split(whereSeparator: \.isWhitespace)
            .compactMap { part in
                let token = String(part)
                return seen.insert(token).inserted ? token : nil
            }
    }

    static func hasQuery(_ query: String) -> Bool {
        !tokens(in: query).isEmpty
    }

    /// 每个关键词分别在任一字段中出现即可；
    /// 例如「微信 会议」可同时命中来源 App 和正文。
    static func matches(query: String, fields: [String]) -> Bool {
        let tokens = tokens(in: query)
        guard !tokens.isEmpty else { return true }
        return matches(tokens: tokens, fields: fields)
    }

    /// 保留语音历史的原始时间顺序与条目 id，不做重排或复制改写。
    static func history(_ entries: [VoiceHistoryEntry], matching query: String) -> [VoiceHistoryEntry] {
        let tokens = tokens(in: query)
        guard !tokens.isEmpty else { return entries }
        return entries.filter { entry in
            matches(tokens: tokens, fields: [entry.text, entry.targetApp])
        }
    }

    static func results(_ records: [ResultStore.Record], matching query: String) -> [ResultStore.Record] {
        let tokens = tokens(in: query)
        guard !tokens.isEmpty else { return records }
        return records.filter {
            matches(tokens: tokens, fields: [$0.sourceText, $0.outputText, $0.engineName, $0.kind.title])
        }
    }

    /// 保留词典的原始顺序与写法；操作时传回原始词条，不传折叠后的文本。
    static func dictionary(_ entries: [String], matching query: String) -> [String] {
        let tokens = tokens(in: query)
        guard !tokens.isEmpty else { return entries }
        return entries.filter { entry in
            matches(tokens: tokens, fields: [entry])
        }
    }

    private static func matches(tokens: [String], fields: [String]) -> Bool {
        let searchableText = normalized(fields.joined(separator: "\n"))
        return tokens.allSatisfy { searchableText.contains($0) }
    }
}
