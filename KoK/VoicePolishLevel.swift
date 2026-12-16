//
//  VoicePolishLevel.swift
//  KoK
//
//  语音整理力度：唯一来源是这里；实时听写、离线评测和设置页共用。
//

import Foundation

enum VoicePolishLevel: String, CaseIterable, Identifiable {
    case light
    case standard
    case formal

    static let defaultsKey = "voice_typing_polish_level"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return "轻度清理"
        case .standard: return "标准整理"
        case .formal: return "正式成文"
        }
    }

    var detail: String {
        switch self {
        case .light:
            return "只去语气词、补标点和明显错字，尽量保留原句。"
        case .standard:
            return "去冗余、合并碎句、补标点和分行，整理成自然书面语。"
        case .formal:
            return "在标准基础上转成正式书面表达，适合邮件和文档。"
        }
    }

    static func current(defaults: UserDefaults = .standard) -> VoicePolishLevel {
        let raw = defaults.string(forKey: defaultsKey) ?? ""
        return VoicePolishLevel(rawValue: raw) ?? .standard
    }
}
