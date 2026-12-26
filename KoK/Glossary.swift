//
//  Glossary.swift
//  KoK
//
//  术语表块：把「个人词典」里的词带进翻译 / 对话 / 总结 / 润色 / 整页 OCR 的系统提示词，
//  让同一个专有名词在所有入口保持一致的写法。
//
//  只做一件事：生成一段短提示。是否启用、注入哪些词由 `VoiceDictionaryStore` 决定。
//

import Foundation

enum Glossary {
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
