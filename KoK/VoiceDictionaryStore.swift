//
//  VoiceDictionaryStore.swift
//  KoK
//
//  个人词典 / 术语表：人名、项目缩写、产品名、领域术语。
//
//  文本处理按本轮输入匹配，语音识别需在听到内容前传入热词，因此单独授权。
//

import Combine
import Foundation

@MainActor
final class VoiceDictionaryStore: ObservableObject {
    static let shared = VoiceDictionaryStore()

    static let maxTerms = 100

    /// 首轮评测后给用户的起步术语表；只种一次，可自行删除。
    static let starterTerms: [String] = [
        "loadUserProfile", "SenseVoice", "SFSpeechRecognizer", "DeepSeek",
        "thinking", "Flash", "Apple Speech", "DMG", "build", "API Key",
        "JSON", "README", "V4.1 Flash", "深言科技", "月之暗面",
        "硅基流动", "Fn", "pull request", "prompt", "token accounting",
    ]
    private static let storageKey = "voice_dictionary_terms"
    private static let starterSeedKey = "voice_dictionary_starter_seeded_v1"
    /// 术语表是否也注入翻译 / 对话 / OCR 的提示词。默认开，可在个人页关掉。
    static let appliesToTextKey = "glossary_applies_to_text"
    private static let speechKey = "glossary_speech_hints_enabled"
    nonisolated static let speechTermLimit = 24
    /// 注入提示词时最多带多少个词，避免长词表拖慢首字、挤占上下文。
    static let promptTermLimit = 30

    @Published private(set) var terms: [String]
    @Published var appliesToText: Bool {
        didSet { defaults.set(appliesToText, forKey: Self.appliesToTextKey) }
    }
    @Published var appliesToSpeech: Bool {
        didSet { defaults.set(appliesToSpeech, forKey: Self.speechKey) }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.terms = defaults.stringArray(forKey: Self.storageKey) ?? []
        self.appliesToText = defaults.object(forKey: Self.appliesToTextKey) as? Bool ?? true
        self.appliesToSpeech = defaults.bool(forKey: Self.speechKey)
    }

    @discardableResult
    func add(_ raw: String) -> Bool {
        let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, terms.count < Self.maxTerms else { return false }

        let normalized = term.lowercased()
        guard !terms.contains(where: { $0.lowercased() == normalized }) else { return false }

        terms.append(term)
        save()
        return true
    }

    func remove(_ term: String) {
        let before = terms.count
        terms.removeAll { $0.caseInsensitiveCompare(term) == .orderedSame }
        if terms.count != before {
            save()
        }
    }

    func removeExactTerms(_ targets: [String]) {
        let selected = Set(targets)
        let before = terms.count
        terms.removeAll { selected.contains($0) }
        if terms.count != before { save() }
    }

    func clear() {
        guard !terms.isEmpty else { return }
        terms.removeAll()
        save()
    }

    /// 一次性添加到现有词典；用户删掉后不会再自动加回。
    func seedStarterTermsIfNeeded() {
        guard !defaults.bool(forKey: Self.starterSeedKey) else { return }
        for term in Self.starterTerms where add(term) {}
        defaults.set(true, forKey: Self.starterSeedKey)
    }

    /// 识别前不存在可匹配的原文，默认不提供任何个人词。限制设在这里而不是依靠调用方。
    func contextualStrings(limit: Int = speechTermLimit) -> [String] {
        guard appliesToSpeech else { return [] }
        return Array(terms.prefix(min(Self.speechTermLimit, max(0, limit))))
    }

    // MARK: - 术语表（翻译 / 对话 / OCR）

    func polishTerms(matching text: String) -> [String] {
        guard appliesToText else { return [] }
        return Glossary.matchingTerms(in: text, terms: terms, limit: Self.promptTermLimit)
    }

    /// 仅听写允许识别器在英文单词中插入空格。和其它文本处理一样，
    /// 本地先匹配，再把命中的词条放入本次请求。
    func dictationTerms(matching text: String) -> [String] {
        guard appliesToText else { return [] }
        return Glossary.matchingDictationTerms(in: text, terms: terms, limit: Self.promptTermLimit)
    }

    /// 仅在原文包含相关词条时才增加提示词。
    func promptBlock(matching text: String) -> String? {
        let selected = polishTerms(matching: text)
        guard !selected.isEmpty else { return nil }
        return Glossary.promptBlock(terms: selected)
    }

    // MARK: - 导入 / 导出

    /// 导出成一行一个词的纯文本，方便备份、迁移和团队共享。
    func exportText() -> String {
        terms.joined(separator: "\n")
    }

    /// 从纯文本导入：按行拆分、去掉空行和重复词，返回实际新增的数量。
    @discardableResult
    func importText(_ text: String) -> Int {
        var added = 0
        for line in text.split(whereSeparator: \.isNewline) {
            let term = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            if add(term) { added += 1 }
        }
        return added
    }

    /// 整体替换词表（导入前先备份、或从备份恢复时用）。
    func replaceAll(_ newTerms: [String]) {
        var seen = Set<String>()
        var unique: [String] = []
        for raw in newTerms {
            let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            let key = term.lowercased()
            guard seen.insert(key).inserted else { continue }
            unique.append(term)
            if unique.count >= Self.maxTerms { break }
        }
        terms = unique
        save()
    }

    /// 按关键词过滤，给个人页的搜索框用。
    func filtered(by keyword: String) -> [String] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return terms }
        return terms.filter { $0.localizedCaseInsensitiveContains(trimmed) }
    }

    private func save() {
        defaults.set(terms, forKey: Self.storageKey)
    }
}

extension Glossary {
    static func matchingDictationTerms(in text: String, terms: [String], limit: Int) -> [String] {
        var selected = matchingTerms(in: text, terms: terms, limit: limit)
        guard selected.count < limit, text.contains(" ") else { return selected }

        // Load user profile → loadUserProfile。只合并 ASCII 空格，不越过换行、
        // 标点或标识符边界，不推断同音词。精确命中的术语优先。
        let lower = text.lowercased()
        let compact = lower.replacingOccurrences(of: " ", with: "")
        for term in terms where !selected.contains(term) {
            guard (2...64).contains(term.count), term.allSatisfy({ $0.isASCII && $0.isLetter }),
                  compact.contains(term.lowercased()) else { continue }
            let spelling = term.lowercased().map(String.init).joined(separator: " *")
            let pattern = #"(?<![a-z0-9_])"# + spelling + #"(?![a-z0-9_])"#
            if lower.range(of: pattern, options: .regularExpression) != nil {
                selected.append(term)
                if selected.count == limit { break }
            }
        }
        return selected
    }
}
