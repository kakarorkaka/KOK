//
//  PronunciationService.swift
//  KoK
//
//  朗读（发音）：把翻译卡片里的原文 / 译文，或任意选中的文字交给系统 TTS。
//
//  这里刻意不接在线音源：
//  - 只读用户明确点的这一段，不自动开口；
//  - 读音由本机 AVSpeechSynthesizer 合成，不消耗模型额度、也不上传文字；
//  - 语言优先看文字本身（假名 / 谚文 / 汉字），纯拉丁文字只在有把握时采信
//    NLLanguageRecognizer —— 单个英文词（apple / resume）经常被识别成别的语言，
//    宁可回落到英语，也不能用丹麦语读 apple。
//

import AVFoundation
import NaturalLanguage

// MARK: - 朗读位置

/// 哪个按钮发起的朗读。
/// 用「卡片 ID + 原文 / 结果」区分，界面上只有正在读的那一个按钮会变成停止。
enum PronunciationSlot: Hashable {
    case source(UUID)
    case result(UUID)
    /// 全局快捷键「朗读选中文字」；不对应某一张卡片。
    case selection
}

enum PronunciationOutcome: Equatable {
    case started(truncated: Bool)
    case stopped
    case empty
    /// 系统没有可用的语音，或系统 TTS 拒绝开始。
    case unavailable
}

// MARK: - 文本准备

struct PronunciationPayload: Equatable {
    let text: String
    let wasTruncated: Bool
}

enum PronunciationText {
    /// 一次最多朗读这么多字。误选整页时不能真的念上几分钟；
    /// 用户随时可以再点一次停止，这里只是第一道保险。
    static let maxCharacters = 500

    /// 合并空白、去掉首尾空白，并限制长度。全是空白时返回 nil。
    static func prepare(_ raw: String) -> PronunciationPayload? {
        let collapsed = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        if collapsed.count <= maxCharacters {
            return PronunciationPayload(text: collapsed, wasTruncated: false)
        }
        return PronunciationPayload(
            text: String(collapsed.prefix(maxCharacters)),
            wasTruncated: true
        )
    }
}

// MARK: - 语言判断

enum PronunciationLanguage {
    static let defaultLanguage = "en-US"

    /// 原文（也用于全局朗读选中文字）：从文字本身判断该用哪种声音。
    static func sourceLanguage(for text: String) -> String {
        if let script = scriptLanguage(for: text) { return script }
        if let confident = confidentLatinLanguage(for: text) { return confident }
        return defaultLanguage
    }

    /// 译文的语言由这次翻译的目标语言决定，比看汉字 / 拉丁字母猜更准。
    /// 自动方向沿用的仍是 makeTarget 的规则：原文含汉字译成英文，否则译成中文。
    static func resultLanguage(
        sourceText: String,
        direction: TranslateDirection
    ) -> String {
        switch direction {
        case .zh: return "zh-CN"
        case .en: return "en-US"
        case .ja: return "ja-JP"
        case .ko: return "ko-KR"
        case .auto:
            return containsHan(sourceText) ? "en-US" : "zh-CN"
        }
    }

    static func containsHan(_ text: String) -> Bool {
        for scalar in text.unicodeScalars where isHan(scalar) {
            return true
        }
        return false
    }

    // MARK: 脚本判断

    private struct ScriptCounts {
        var han = 0
        var kana = 0
        var hangul = 0
    }

    /// 汉字优先按中文读（产品里的「中文」指简体中文）；日文假名、韩文谚文
    /// 有各自独有的文字系统，先于汉字判断。纯拉丁文字交给 NLLanguageRecognizer。
    private static func scriptLanguage(for text: String) -> String? {
        var counts = ScriptCounts()
        for scalar in text.unicodeScalars {
            if isHan(scalar) { counts.han += 1 }
            else if isKana(scalar) { counts.kana += 1 }
            else if isHangul(scalar) { counts.hangul += 1 }
        }
        if counts.kana > 0 { return "ja-JP" }
        if counts.hangul > 0 { return "ko-KR" }
        // 中文句子里夹着 Xcode / Swift 这类英文术语很常见；
        // 只要出现汉字就按中文读，不让拉丁字母把整句带去英语声音。
        if counts.han > 0 { return "zh-CN" }
        return nil
    }

    /// 单个词的语言识别很不可靠（实测 "apple" → 土耳其语 0.13、"resume" → 丹麦语 0.40）。
    /// 只有高置信度才采用，否则回落到英语；长句里的法语 / 德语等仍能正常发音。
    private static func confidentLatinLanguage(for text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let dominant = recognizer.dominantLanguage else { return nil }
        let confidence = recognizer.languageHypotheses(withMaximum: 3)[dominant] ?? 0
        guard confidence >= 0.75 else { return nil }
        return localeIdentifier(forLanguageCode: dominant.rawValue)
    }

    private static func localeIdentifier(forLanguageCode code: String) -> String {
        switch code {
        case "en": return "en-US"
        case "zh", "zh-Hans": return "zh-CN"
        case "zh-Hant": return "zh-TW"
        case "ja": return "ja-JP"
        case "ko": return "ko-KR"
        case "fr": return "fr-FR"
        case "de": return "de-DE"
        case "es": return "es-ES"
        case "it": return "it-IT"
        case "pt": return "pt-PT"
        case "ru": return "ru-RU"
        default: return code
        }
    }

    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
             0x20000...0x2A6DF, 0x2A700...0x2EBEF, 0x30000...0x3134F:
            return true
        default:
            return false
        }
    }

    private static func isKana(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D, 0x1B000...0x1B16F:
            return true
        default:
            return false
        }
    }

    private static func isHangul(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F,
             0xAC00...0xD7AF, 0xD7B0...0xD7FF:
            return true
        default:
            return false
        }
    }

}

// MARK: - 朗读引擎

/// 可注入的朗读引擎。生产用系统 TTS，测试用假的记录调用。
@MainActor
protocol SpeechEngine: AnyObject {
    /// 一句话自然结束或被取消时回调。参数是发起时传入的 id。
    var onFinish: ((UUID) -> Void)? { get set }

    /// 开始朗读。返回 false 表示没有可用语音 / 无法开始。
    @discardableResult
    func speak(id: UUID, text: String, language: String) -> Bool
    func stop()
}

/// AVSpeechSynthesizer 的薄包装。只保留「一次只读一句」这一条状态。
@MainActor
final class SystemSpeechEngine: NSObject, SpeechEngine, AVSpeechSynthesizerDelegate {
    var onFinish: ((UUID) -> Void)?

    /// 保留当前这句话本身，用对象身份而不是 ObjectIdentifier 来认领回调：
    /// 旧句子释放后，新句子可能恰好复用到同一个地址。
    private var activeUtterance: AVSpeechUtterance?
    private var activeRequestID: UUID?

    /// 延迟到第一次朗读时才创建：绝大多数 ChatViewModel 实例从不说话（尤其测试）。
    private lazy var synthesizer: AVSpeechSynthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        return synthesizer
    }()

    func speak(id: UUID, text: String, language: String) -> Bool {
        let voice = AVSpeechSynthesisVoice(language: language)
            ?? AVSpeechSynthesisVoice(language: "en-US")
            ?? AVSpeechSynthesisVoice(language: "en")
        guard let voice else {
            Diagnostics.log("pronunciation: 没有可用的系统语音 language=\(language)")
            return false
        }

        if activeUtterance != nil || synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        // 默认语速对单个词最自然；读长句时用户随时可以点同一个按钮停下。
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate

        activeUtterance = utterance
        activeRequestID = id
        synthesizer.speak(utterance)
        return true
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// delegate 回调回到 MainActor 处理；旧句子晚到的 didCancel 由对象身份挡住。
    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        nonisolated(unsafe) let utterance = utterance
        Task { @MainActor [weak self] in self?.finish(utterance) }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        nonisolated(unsafe) let utterance = utterance
        Task { @MainActor [weak self] in self?.finish(utterance) }
    }

    private func finish(_ utterance: AVSpeechUtterance) {
        // 被新的朗读顶掉时，旧句子的 didCancel 可能晚到；只认当前这一句。
        guard utterance === activeUtterance else { return }
        activeUtterance = nil
        guard let id = activeRequestID else { return }
        activeRequestID = nil
        onFinish?(id)
    }
}
