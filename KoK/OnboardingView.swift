import SwiftUI

/// 首次引导只给一个主按钮；权限不在引导里申请，示例也不会自动发送。
struct OnboardingView: View {
    let onOpenSettings: (SettingsTab) -> Void
    let onDismiss: () -> Void
    var onTrySample: (() -> Void)? = nil

    @ObservedObject private var engines = EngineManager.shared
    @ObservedObject private var hotKeys = HotKeyManager.shared
    @ObservedObject private var voiceShortcuts = VoiceShortcutManager.shared
    @State private var alternative: HotKeyManager.Shortcut?

    private var hasService: Bool { !engines.engines.isEmpty }
    private var conflict: Bool { hotKeys.conflictedActions.contains(.translate) }

    var body: some View {
        let plan = OnboardingCopy.plan(hasService: hasService, canChat: !engines.chatEngines.isEmpty)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                KOKBrandMark(size: 36).accessibilityHidden(true)
                Text(plan.title)
                    .font(KOKType.title)
                    .accessibilityAddTraits(.isHeader)
            }

            Text(plan.detail)
                .font(KOKType.body)
                .foregroundStyle(KOKColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            usageNote
            shortcutRemediation

            Text(OnboardingCopy.permissionNote)
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button("以后再说") { finish(onDismiss) }
                    .buttonStyle(KOKSubtleButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Spacer(minLength: 0)
                Button(plan.primaryTitle) {
                    switch plan.primaryAction {
                    case .addService:
                        finish { onOpenSettings(.models) }
                    case .trySample:
                        finish(onTrySample ?? onDismiss)
                    case .dismiss:
                        finish(onDismiss)
                    }
                }
                .buttonStyle(KOKPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .font(KOKType.label)
        .foregroundStyle(KOKColor.ink)
        .fixedSize(horizontal: false, vertical: true)
        .padding(22)
        .frame(width: 360)
        .background(KOKColor.surface)
        .tint(KOKAccent.base)
        .onChange(of: conflict, initial: true) { _, blocked in
            alternative = blocked ? hotKeys.suggestedAlternative(for: .translate) : nil
        }
    }

    private var usageNote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(OnboardingCopy.usageHeading)
                .font(KOKType.label.weight(.semibold))
            Text(usageHint)
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KOKColor.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: KOKRadius.control, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    private var usageHint: String {
        let translation = OnboardingCopy.translateHint(
            shortcut: hotKeys.shortcut(for: .translate)?.displayString,
            conflicted: conflict
        )
        let dictation = OnboardingCopy.dictationHint(
            shortcut: voiceShortcuts.shortcut.displayString,
            enabled: voiceShortcuts.shortcut.isEnabled
        )
        return OnboardingCopy.usageHint(translation: translation, dictation: dictation)
    }

    /// 正常路径不展示修复控件；只有快捷键被占用或缺失时才出现一条补救入口。
    @ViewBuilder private var shortcutRemediation: some View {
        if conflict, let alternative {
            HStack(spacing: 6) {
                Text(OnboardingCopy.occupiedShortcutHint)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                Button(OnboardingCopy.swapShortcutTitle(alternative.displayString)) {
                    hotKeys.applySuggestedAlternative(for: .translate)
                }
                .buttonStyle(KOKLinkButtonStyle())
            }
        } else if conflict || hotKeys.shortcut(for: .translate) == nil {
            HStack(spacing: 6) {
                Text(conflict ? OnboardingCopy.occupiedShortcutHint : OnboardingCopy.missingShortcutHint)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                Button(OnboardingCopy.openShortcutSettingsTitle) {
                    onOpenSettings(.general)
                }
                .buttonStyle(KOKLinkButtonStyle())
            }
        }
    }

    private func finish(_ action: () -> Void) {
        UsageMetricsStore.shared.record(.onboardingCompleted)
        action()
    }
}

enum OnboardingCopy {
    struct Plan: Equatable {
        enum PrimaryAction: Equatable {
            case addService
            case trySample, dismiss
        }

        let title: String
        let detail: String
        let primaryTitle: String
        let primaryAction: PrimaryAction
    }

    static let usageHeading = "以后还可以"
    static let followUpHint = "译文出现后，在卡片上可继续追问"
    static let permissionNote = "权限只在实际使用时请求，可先跳过。"
    static let occupiedShortcutHint = "选中翻译的快捷键被占用。"
    static let missingShortcutHint = "选中翻译还没有快捷键。"
    static let openShortcutSettingsTitle = "设置快捷键"

    static func plan(hasService: Bool, canChat: Bool = true) -> Plan {
        guard hasService else {
            return Plan(
                title: "先添加一个翻译服务",
                detail: "添加或启用一个翻译服务，就能开始翻译。",
                primaryTitle: "添加服务",
                primaryAction: .addService
            )
        }
        guard canChat else {
            return Plan(title: "选中文字，开始翻译", detail: "在任意文档里选一句话，按翻译快捷键。选区会发给当前翻译服务。",
                        primaryTitle: "知道了", primaryAction: .dismiss)
        }
        return Plan(
            title: "先试一句翻译",
            detail: "打开示例会在输入框预填一句话。你可以修改，按回车才会发给当前对话服务。",
            primaryTitle: "打开示例",
            primaryAction: .trySample
        )
    }

    /// 只有当前快捷键可用时才提翻译；冲突或缺失交给修复入口，避免同时出现两条提示。
    static func translateHint(shortcut: String?, conflicted: Bool) -> String? {
        guard !conflicted,
              let shortcut,
              !shortcut.isEmpty,
              shortcut != "未设置" else { return nil }
        return "选中文字按 \(shortcut) 翻译"
    }

    static func dictationHint(shortcut: String, enabled: Bool) -> String {
        guard enabled, !shortcut.isEmpty, shortcut != "未设置" else {
            return "听写快捷键未启用，可在设置中开启"
        }
        return "按 \(shortcut) 听写"
    }

    static func usageHint(translation: String?, dictation: String) -> String {
        var parts: [String] = []
        if let translation, !translation.isEmpty {
            parts.append(translation)
        }
        parts.append(dictation)
        parts.append(followUpHint)
        return parts.joined(separator: "；") + "。"
    }

    static func swapShortcutTitle(_ shortcut: String) -> String {
        "换成 \(shortcut)"
    }
}
