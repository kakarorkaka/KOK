//
//  ActionTextStep.swift
//  KoK
//
//  动作工作台的本地文本整理步骤：不联网、不调用模型，只做确定性的逐行文本变换。
//  `suggest` 只识别整句都由已知步骤短语组成的简体中文指令；只要有一个子句不认识就返回 nil，
//  让调用方退回 AI 动作，避免把普通 AI 要求误当成纯本地指令。
//

import Foundation

/// 纯本地的文本整理步骤。多个步骤按数组顺序逐个执行，每一步的输入是上一步的输出。
///
/// 行约定：
/// - `apply` 先把 CRLF（以及孤立的 CR）统一成 LF，输出只用 LF。
/// - 行由 LF 分隔。除 `sortLines` 外，文本末尾的换行都按普通空行参与处理。
nonisolated enum ActionTextStep: String, Codable, CaseIterable, Hashable, Sendable {
    /// 去掉每行行首与行尾的空白；行数不变，空行保留。
    case trimLines
    /// 删除空行和只含空白的行；其余行原样保留，不裁剪。
    case removeEmptyLines
    /// 按整行精确内容去重，只保留第一次出现的位置；空行也按普通行参与去重。
    case uniqueLines
    /// 给每个非空行加 `• `；已经带项目符号的行（含前导缩进）保持不变。
    case bullets
    /// 剥掉行首旧编号后，给每个非空行从 1 开始连续编号为 `1. `；空行不占编号。
    case numbered
    /// 升序排序：忽略大小写与宽度、数字按自然序、按简体中文区域设置比较；
    /// 比较结果相同时保持原有先后。文本末尾的连续换行视为行终止符，不参与排序。
    case sortLines
    /// 全文转大写。
    case uppercase
    /// 全文转小写。
    case lowercase

    /// 界面用的中文短名称。
    var title: String {
        switch self {
        case .trimLines: return "去首尾空白"
        case .removeEmptyLines: return "去空行"
        case .uniqueLines: return "去重"
        case .bullets: return "加项目符号"
        case .numbered: return "加序号"
        case .sortLines: return "排序"
        case .uppercase: return "转大写"
        case .lowercase: return "转小写"
        }
    }

    /// 对一段文本执行本步骤。纯函数，不读写任何外部状态。
    func apply(_ text: String) -> String {
        let normalized = Self.normalizedLineEndings(text)
        switch self {
        case .trimLines:
            return Self.lines(of: normalized)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .joined(separator: "\n")
        case .removeEmptyLines:
            return Self.lines(of: normalized)
                .filter { !Self.isBlank($0) }
                .joined(separator: "\n")
        case .uniqueLines:
            var seen = Set<String>()
            return Self.lines(of: normalized)
                .filter { seen.insert($0).inserted }
                .joined(separator: "\n")
        case .bullets:
            return Self.lines(of: normalized)
                .map(Self.bulletLine)
                .joined(separator: "\n")
        case .numbered:
            var number = 0
            let numbered = Self.lines(of: normalized).map { line -> String in
                guard !Self.isBlank(line) else { return line }
                number += 1
                let content = Self.removingNumberPrefix(from: line)
                return content.isEmpty ? "\(number)." : "\(number). \(content)"
            }
            return numbered.joined(separator: "\n")
        case .sortLines:
            return Self.sortedText(normalized)
        case .uppercase:
            return normalized.uppercased()
        case .lowercase:
            return normalized.lowercased()
        }
    }

    // MARK: - 本地指令识别

    /// 尝试把一条指令整句识别为纯本地步骤序列，按指令中的先后顺序返回（重复提到的步骤只保留一次）。
    ///
    /// 只有整句都由已知步骤短语组成时才返回非空数组：
    /// - 子句用 `、` `，` `；` `。` 等标点、空白或换行分隔，也可用「然后 / 接着 / 再 / 并 / 和 / 最后」等连接词连接；
    /// - 每个子句只允许带有限的白名单前后缀（如「请」「帮我」「把这段文字」「给每行」「全部」「一下」「吧」）；
    /// - 任一子句无法完整对应到已知短语就返回 `nil`，不做包含匹配，也不猜测残缺指令。
    ///
    /// 因此「去空行、去重、加序号」「去掉空行，然后去重」「整理成列表」可以识别；
    /// 「把这段话翻译成英文并去重」「排序后用更正式的语气改写」「写一个冒泡排序」都返回 `nil`。
    static func suggest(_ instruction: String) -> [ActionTextStep]? {
        guard let normalized = normalizedInstruction(instruction) else { return nil }
        var steps: [ActionTextStep] = []
        for clause in clauses(in: normalized) {
            guard let parsed = phrases(forClause: clause) else { return nil }
            for step in parsed where !steps.contains(step) {
                steps.append(step)
            }
        }
        return steps.isEmpty ? nil : steps
    }

    /// 句末可忽略的标点；指令结尾只剩这些内容时视为空指令。
    private static let trailingPunctuation: Set<Character> = ["。", "．", ".", "！", "!", "？", "?", "；", ";", "，", ",", "、"]

    private static func normalizedInstruction(_ instruction: String) -> String? {
        var text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, trailingPunctuation.contains(last) || last.isWhitespace {
            text.removeLast()
        }
        return text.isEmpty ? nil : text
    }

    /// 连接词把子句切开；多字词在前，避免「并且」被「并」先切碎。
    private static let connectors: [String] = [
        "然后", "接着", "最后", "另外", "并且", "同时", "以及", "还有", "并", "再", "和", "与", "及"
    ]

    private static let clauseDelimiters = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "，,、；;。．.！!？?"))

    private static func clauses(in text: String) -> [String] {
        var prepared = text
        for connector in connectors {
            prepared = prepared.replacingOccurrences(of: connector, with: "\n")
        }
        return prepared.components(separatedBy: clauseDelimiters)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// 子句开头可剥离的白名单前缀（长的先匹配，「把这段文字」不会被只剥掉「把」）。
    private static let clausePrefixes: [String] = [
        "请帮我", "帮我", "请", "麻烦",
        "把这段文字", "把这段内容", "把这段文本", "把下面的文字", "把下面的内容", "把以下文字", "把以下内容",
        "把原文", "把文字", "把文本", "把内容", "把字母", "把英文",
        "将这段文字", "将这段内容", "将下面的文字", "将以下内容", "将原文", "将文字", "将字母", "将英文",
        "对这段文字", "对下面的内容", "对原文", "对文字",
        "给每一行", "给每行", "给所有行", "在每一行前面", "在每一行前", "在每行前面", "在每行前", "在每行开头",
        "每行前面", "每行前", "每行开头", "每行", "字母", "英文"
    ].sorted { $0.count > $1.count }

    /// 短语前可省略的修饰词（如「全部转成大写」中的「全部」）与短语后可省略的语气词。
    private static let leadingFillers = ["全部", "全都", "一律", "统一", "都"]
    private static let trailingFillers = ["一下", "吧", "哦", "就行", "即可", "就好"]

    /// 子句必须完整识别；白名单前后缀之外多一个字都返回 nil。
    private static func phrases(forClause clause: String) -> [ActionTextStep]? {
        var text = clause.trimmingCharacters(in: .whitespaces)
        while !text.isEmpty {
            if let steps = phrases[text] { return steps }
            if let prefix = clausePrefixes.first(where: { text.hasPrefix($0) }) {
                text.removeFirst(prefix.count)
            } else if let filler = leadingFillers.first(where: { text.hasPrefix($0) }) {
                text.removeFirst(filler.count)
            } else if let suffix = trailingFillers.first(where: { text.hasSuffix($0) }) {
                text.removeLast(suffix.count)
            } else {
                return nil
            }
            text = text.trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// 已知指令短语到步骤序列的映射。短语本身不含连接词，切子句时不会被切断。
    private static let phrases: [String: [ActionTextStep]] = {
        var map: [String: [ActionTextStep]] = [:]

        func add(_ steps: [ActionTextStep], _ words: [String]) {
            for word in words where map[word] == nil { map[word] = steps }
        }

        add([.trimLines], [
            "去首尾空白", "去掉首尾空白", "去首尾空格", "去掉首尾空格", "清除首尾空白", "清理首尾空白",
            "去掉每行首尾空白", "去掉每行首尾空格", "去掉行首行尾空白", "去掉行首行尾空格", "清理每行首尾空白"
        ])
        add([.removeEmptyLines], [
            "去空行", "去掉空行", "去除空行", "删除空行", "删掉空行", "删空行", "移除空行", "清空空行",
            "去空白行", "去掉空白行", "删除空白行", "删除所有空行", "去掉所有空行", "删除所有空白行"
        ])
        add([.uniqueLines], [
            "去重", "去重复", "去掉重复", "去除重复", "删除重复", "移除重复", "去重行", "去重复行",
            "去掉重复行", "去除重复行", "删除重复行", "删除重复项", "去掉重复项", "删除重复内容"
        ])
        add([.bullets], [
            "加项目符号", "加上项目符号", "添加项目符号", "增加项目符号", "加圆点", "添加圆点", "加列表符号", "添加列表符号"
        ])
        add([.numbered], [
            "加序号", "加上序号", "添加序号", "增加序号", "加编号", "加上编号", "添加编号", "编号", "自动编号", "加数字编号"
        ])
        add([.sortLines], [
            "排序", "排个序", "升序排序", "升序排列", "按升序排序", "按字母排序", "按字母顺序排序",
            "字母排序", "按行排序", "字典序排序"
        ])
        add([.uppercase], [
            "转大写", "转成大写", "转为大写", "转换成大写", "换成大写", "改成大写", "改为大写", "变成大写", "变大写", "大写"
        ])
        add([.lowercase], [
            "转小写", "转成小写", "转为小写", "转换成小写", "换成小写", "改成小写", "改为小写", "变成小写", "变小写", "小写"
        ])

        // 整理/转成列表：先去掉空行再加列表标记，空行不会变成空项目。
        for verb in ["整理成", "转成", "转为", "转换成", "改成", "改为", "变成", "排成", "生成"] {
            add([.removeEmptyLines, .bullets], [verb + "列表", verb + "无序列表", verb + "项目符号列表"])
            add([.removeEmptyLines, .numbered], [verb + "有序列表", verb + "编号列表"])
        }
        return map
    }()

    // MARK: - apply 辅助

    private static func normalizedLineEndings(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func lines(of text: String) -> [String] {
        text.components(separatedBy: "\n")
    }

    private static func isBlank(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// 去掉行首横向空白（不碰行尾）。
    private static func lstrip(_ line: String) -> String {
        String(line.drop(while: { $0.isWhitespace }))
    }

    private static let bulletMarkers: Set<Character> = ["-", "*", "+", "•", "·", "‣", "◦", "▪"]

    /// 是否已经带项目符号。ASCII 的 `-` `*` `+` 后面必须跟空白（或独占一行）才算列表符号，
    /// 避免把 `-5`、`*重点*`、`+1` 当成已有列表。
    private static func hasBulletPrefix(_ line: String) -> Bool {
        let content = lstrip(line)
        guard let first = content.first, bulletMarkers.contains(first) else { return false }
        guard first == "-" || first == "*" || first == "+" else { return true }
        let rest = content.dropFirst()
        return rest.isEmpty || rest.first == " " || rest.first == "\t"
    }

    private static func bulletLine(_ line: String) -> String {
        if isBlank(line) || hasBulletPrefix(line) { return line }
        return "• " + lstrip(line)
    }

    /// 剥掉行首旧编号（`1. `、`1．`、`1)`、`1）`、`1、`、`（1）`、`(1)`），只认 1–3 位数字，
    /// 避免把 `2024. 年度总结` 或 `1.5 元` 当成编号。没有编号时只去掉前导空白。
    private static func removingNumberPrefix(from line: String) -> String {
        let content = lstrip(line)
        let characters = Array(content)
        guard let length = numberPrefixLength(in: characters) else { return content }
        return lstrip(String(characters[length...]))
    }

    private static func numberPrefixLength(in characters: [Character]) -> Int? {
        let count = characters.count
        guard count > 0 else { return nil }

        if characters[0] == "(" || characters[0] == "（" {
            var index = 1
            while index < count, index <= 3, isASCIIDigit(characters[index]) { index += 1 }
            guard index > 1, index < count,
                  characters[index] == ")" || characters[index] == "）" else { return nil }
            return index + 1
        }

        var index = 0
        while index < count, index < 3, isASCIIDigit(characters[index]) { index += 1 }
        guard index > 0, index < count, !isASCIIDigit(characters[index]) else { return nil }
        switch characters[index] {
        case "、":
            return index + 1
        case ".", "．", ")", "）":
            // 「1.5」「2.0」这类小数不是编号
            if index + 1 < count, isASCIIDigit(characters[index + 1]) { return nil }
            return index + 1
        default:
            return nil
        }
    }

    private static func isASCIIDigit(_ character: Character) -> Bool {
        character.isASCII && character.isNumber
    }

    /// 排序用的固定区域设置，保证同一份文本在不同机器上的结果一致。
    private static let sortLocale = Locale(identifier: "zh_Hans_CN")

    private static let sortOptions: String.CompareOptions = [.caseInsensitive, .numeric, .widthInsensitive]

    private static func sortedText(_ text: String) -> String {
        // 末尾连续换行当成行终止符原样保留，不参与排序。
        let body = String(text.reversed().drop(while: { $0 == "\n" }).reversed())
        guard !body.isEmpty else { return text }
        let trailingNewlines = String(text.dropFirst(body.count))
        let sorted = body.components(separatedBy: "\n")
            .enumerated()
            .sorted { lhs, rhs in
                let order = lhs.element.compare(
                    rhs.element,
                    options: sortOptions,
                    range: nil,
                    locale: sortLocale
                )
                if order == .orderedSame { return lhs.offset < rhs.offset }
                return order == .orderedAscending
            }
            .map(\.element)
            .joined(separator: "\n")
        return sorted + trailingNewlines
    }
}
