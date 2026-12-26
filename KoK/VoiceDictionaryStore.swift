//
//  VoiceDictionaryStore.swift
//  KoK
//
//  个人词典 / 术语表：人名、项目缩写、产品名、领域术语。
//
//  同一份词表会同时用于：
//  - SFSpeechRecognizer 的 contextualStrings（帮助识别）；
//  - AI 整理的系统提示词（帮助保留正确拼写）；
//  - 翻译 / 对话 / 总结 / 润色 / 整页 OCR 的系统提示词（术语表块）。
//
//  「一处维护，处处生效」：术语只在「设置 ▸ 个人 ▸ 个人词典」里维护。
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
    /// 注入提示词时最多带多少个词，避免长词表拖慢首字、挤占上下文。
    static let promptTermLimit = 30

    @Published private(set) var terms: [String]

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.terms = defaults.stringArray(forKey: Self.storageKey) ?? []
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

    /// 给语音识别做 contextualStrings 提示：自定义词优先，限制总数。
    func contextualStrings(limit: Int = 24) -> [String] {
        Array(terms.prefix(max(0, limit)))
    }

    // MARK: - 术语表（翻译 / 对话 / OCR）

    /// 术语表是否注入文本类提示词。
    var appliesToText: Bool {
        get { defaults.object(forKey: Self.appliesToTextKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.appliesToTextKey) }
    }

    /// 注入系统提示词的术语表块；关闭、没有词或只有起步词时返回 nil。
    func promptBlock() -> String? {
        guard appliesToText else { return nil }
        let selected = Array(terms.prefix(Self.promptTermLimit))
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
