import SwiftUI
import AppKit

enum KOKAppearance: String, CaseIterable {
    case system, light, dark
    static let key = "kok_appearance"

    static func saved(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .system
    }

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var name: NSAppearance.Name? {
        switch self {
        case .system: nil
        case .light: .aqua
        case .dark: .darkAqua
        }
    }

    func apply() {
        // nil 恢复动态继承，而不是将系统此刻的颜色保存成固定值。
        NSApp.appearance = name.flatMap { NSAppearance(named: $0) }
    }
}

struct AppearanceSettingsRow: View {
    @AppStorage(KOKAppearance.key) private var preference = KOKAppearance.system.rawValue

    var body: some View {
        SettingsRow("外观") {
            Picker("外观", selection: Binding(
                get: { KOKAppearance(rawValue: preference) ?? .system },
                set: { preference = $0.rawValue; $0.apply() }
            )) {
                ForEach(KOKAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
        }
    }
}

extension OnboardingCopy {
    static let sampleText = "AI where you work."
    static let windowSize = CGSize(width: 520, height: 460)
}

extension ChatViewModel {
    var canStartGuideSample: Bool {
        input.isEmpty && context == nil && !isStreaming && !isListening && !isTranscribing
    }

    @discardableResult
    func startGuideSample() -> Bool {
        guard canStartGuideSample else { return false }
        prepareForNewOpening()
        activeAction = .translate
        return runTransform(text: OnboardingCopy.sampleText, action: .translate, origin: nil)
    }
}
