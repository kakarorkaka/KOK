//
//  VoiceDictionaryStore.swift
//  KoK
//
//  语音输入的个人词典：人名、项目缩写、产品名、领域术语。
//
//  同一份词表会同时用于：
//  - SFSpeechRecognizer 的 contextualStrings（帮助识别）；
//  - AI 整理的系统提示词（帮助保留正确拼写）。
//
//  先只做手动维护；以后有了语音历史，再加「从纠正中自动收藏」。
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

    private func save() {
        defaults.set(terms, forKey: Self.storageKey)
    }
}
