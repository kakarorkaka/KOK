//
//  VoicePolishPrompt.swift
//  KoK
//
//  语音输入整理提示词的唯一来源。
//  实时听写和离线评测共用，避免「测的那套」和「线上那套」悄悄分叉。
//

import Foundation

enum VoicePolishPrompt {
    static let base = """
    你是语音输入的后处理助手。把用户口述的内容整理成清晰、自然、可直接发送的书面文字：
    - 去掉语气词、重复、明显口误；
    - 保留原意、称呼、数字、专有名词、代码和链接；
    - 用户说中文就输出中文，说英文就输出英文；
    - 不要添加原文没有的信息；
    - 只输出最终文本，不要解释、不要加引号、不要用代码块包裹正文。
    """

    static func systemPrompt(
        appName: String?,
        bundleIdentifier: String?,
        terms: [String],
        appToneEnabled: Bool
    ) -> String {
        var prompt = base

        if !terms.isEmpty {
            prompt += "\n\n用户自定义词典（出现这些词时优先按此拼写，不要擅自替换）：\n"
            prompt += terms.prefix(50).joined(separator: "、")
        }

        if appToneEnabled {
            prompt += "\n\n" + toneInstruction(appName: appName, bundleIdentifier: bundleIdentifier)
        }

        return prompt
    }

    /// 按目标 App 调整语气。没有真实 NSRunningApplication 时（例如离线评测），
    /// 用 manifest 里的 App 名称即可命中同一套映射。
    static func toneInstruction(appName: String?, bundleIdentifier: String?) -> String {
        guard let name = appName, !name.isEmpty else {
            return "当前没有可靠的目标 App 信息。请输出自然、清晰、可直接发送的书面语。"
        }

        let id = (bundleIdentifier ?? "").lowercased()
        let lowerName = name.lowercased()

        let mailTokens = ["mail", "outlook", "邮件", "foxmail", "spark"]
        let chatTokens = ["wechat", "微信", "slack", "telegram", "discord", "whatsapp", "messages", "imessage", "qq"]
        let codeTokens = ["xcode", "terminal", "iterm", "vscode", "visual studio code", "cursor", "warp"]
        let docTokens = ["notes", "备忘录", "obsidian", "notion", "bear", "pages", "word"]

        if mailTokens.contains(where: { id.contains($0) || lowerName.contains($0) }) {
            return "当前目标 App：\(name)（邮件/正式沟通）。语气正式、结构清晰，避免口语、俚语和随意的缩写。"
        }
        if chatTokens.contains(where: { id.contains($0) || lowerName.contains($0) }) {
            return "当前目标 App：\(name)（即时通讯）。语气自然、口语化、简洁，像平时聊天，不要过度书面化。"
        }
        if codeTokens.contains(where: { id.contains($0) || lowerName.contains($0) }) {
            return "当前目标 App：\(name)（代码/终端）。保留代码、命令、标识符、日志、路径和数字，不要擅自格式化或改写命令。"
        }
        if docTokens.contains(where: { id.contains($0) || lowerName.contains($0) }) {
            return "当前目标 App：\(name)（笔记/文档）。结构清晰、分句自然，必要时用短段落或列表表达。"
        }
        return "当前目标 App：\(name)。根据该 App 的使用场景，选择自然、合适的语气。"
    }
}
