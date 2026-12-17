//
//  VoiceTranscriptAccumulator.swift
//  KoK
//
//  SFSpeechRecognizer 的本地识别会在停顿或句子边界后只保留新一段的
//  bestTranscription；直接覆盖就会丢掉已经说过的内容。这里把「已完成段」
//  和「当前段」分开保存，显示和最终结果都用两者拼接后的文本。
//

import Foundation

struct VoiceTranscriptAccumulator {
    /// 已经完整收尾的识别段（通常是停顿前的那一句）
    private(set) var committedSegment = ""
    /// 当前还在变化的识别段
    private(set) var currentSegment = ""

    var text: String {
        Self.join(committedSegment, currentSegment)
    }

    mutating func reset() {
        committedSegment = ""
        currentSegment = ""
    }

    /// 接收一条 SFSpeechRecognizer 结果，返回当前应该展示 / 最终使用的完整文本。
    ///
    /// - Parameters:
    ///   - candidate: `bestTranscription.formattedString`
    ///   - isFinalSegment: 这条结果已经收尾了一个识别段（系统的 `isFinal`、
    ///     `speechRecognitionMetadata != nil`，或者首段置信度大于 0）。
    @discardableResult
    mutating func accept(_ candidate: String, isFinalSegment: Bool) -> String {
        let candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return text }

        if isFinalSegment {
            if committedSegment.isEmpty {
                committedSegment = candidate
            } else if candidate.hasPrefix(committedSegment) {
                // 有些路径 / 系统版本会把已经提交的内容一起带回来。
                // 这是整段的更新，不能重复追加。
                committedSegment = candidate
            } else {
                // 本地识别在停顿后只给新的一段；旧内容必须保留。
                committedSegment = Self.join(committedSegment, candidate)
            }
            currentSegment = ""
        } else if !committedSegment.isEmpty, candidate.hasPrefix(committedSegment) {
            // 已提交的段仍然包含在累积 partial 里，去掉前缀避免重复。
            currentSegment = String(candidate.dropFirst(committedSegment.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            currentSegment = candidate
        }
        return text
    }

    private static func join(_ left: String, _ right: String) -> String {
        guard !left.isEmpty else { return right }
        guard !right.isEmpty else { return left }
        guard let last = left.last, let first = right.first else { return left + right }
        guard !last.isWhitespace, !first.isWhitespace else { return left + right }
        guard !isCJK(last), !isCJK(first) else { return left + right }
        // 英文等空格分词语言，在段与段之间补一个空格；句末标点后也要补。
        guard !first.isPunctuation, !first.isSymbol else { return left + right }
        return left + " " + right
    }

    private static func isCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x3000...0x303F, // CJK punctuation
             0x3040...0x30FF, // Hiragana / Katakana
             0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xF900...0xFAFF,
             0xFF00...0xFFEF, // full-width punctuation/forms
             0x20000...0x2A6DF:
            return true
        default:
            return false
        }
    }
}
