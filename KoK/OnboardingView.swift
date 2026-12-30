import SwiftUI

/// 只检查状态；授权与示例请求均需用户明确点击。
struct OnboardingView: View {
    let onOpenSettings: (SettingsTab) -> Void
    let onDismiss: () -> Void
    var onTrySample: (() -> Void)? = nil
    var onActions: (() -> Void)?

    @ObservedObject private var engines = EngineManager.shared
    @ObservedObject private var hotKeys = HotKeyManager.shared
    @ObservedObject private var voiceShortcuts = VoiceShortcutManager.shared
    @State private var alternative: HotKeyManager.Shortcut?

    @State private var trusted: Bool
    private let serviceOverride: Bool?

    init(onOpenSettings: @escaping (SettingsTab) -> Void, onDismiss: @escaping () -> Void,
         onTrySample: (() -> Void)? = nil, accessibilityGranted: Bool = Permissions.accessibilityTrusted,
         serviceAvailable: Bool? = nil, onActions: (() -> Void)? = nil) {
        self.onOpenSettings = onOpenSettings
        self.onDismiss = onDismiss
        self.onTrySample = onTrySample
        self.onActions = onActions
        _trusted = State(initialValue: accessibilityGranted)
        serviceOverride = serviceAvailable
    }
    @State private var voiceReady = Permissions.voicePermissionSatisfied
    @State private var requestingVoice = false
    @State private var waiting = false
    private var conflict: Bool { hotKeys.conflictedActions.contains(.translate) }

    var body: some View {
        let plan = OnboardingCopy.plan(hasService: serviceOverride ?? (engines.selectedEngine != nil))
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                KOKBrandMark(size: 36).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("KoK Actions").font(KOKType.title).accessibilityAddTraits(.isHeader)
                    Text("把常做的事变成快捷键。先试试润色、精简或回复。")
                        .font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
                }
                Spacer(minLength: 4)
                if let onActions {
                    Button("探索动作", action: onActions).buttonStyle(KOKPrimaryButtonStyle())
                }
            }
            if !trusted {
                Text("要处理其他应用的选中文字，请在「辅助功能」里允许 KoK 取词和粘贴。也可以先手动输入。")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("打开系统设置") {
                        waiting = true
                        Permissions.grantAccessibility()
                    }.buttonStyle(KOKSubtleButtonStyle())
                    if waiting { Text("正在检查授权…").foregroundStyle(KOKColor.inkSecondary) }
                }
            } else {
                Label("已允许读取选区和粘贴", systemImage: "checkmark.circle.fill").foregroundStyle(KOKColor.success)
            }
            usageNote
            shortcutRemediation
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(VoiceInputService.requiresSpeechPermission ? "麦克风与语音识别（可选）" : "麦克风（可选）").bold()
                    Text("语音交给所选识别服务，整理文字时会使用所选模型。")
                        .font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
                }
                Spacer()
                if voiceReady { Text("已开启").foregroundStyle(KOKColor.success) }
                else {
                    Button(Permissions.voiceSettingsRequired ? "打开系统设置" : "开启") {
                        requestingVoice = true
                        Task {
                            await Permissions.grantVoice()
                            requestingVoice = false
                            refresh()
                        }
                    }.buttonStyle(KOKSubtleButtonStyle()).disabled(requestingVoice)
                }
            }
            Spacer(minLength: 0)
            Divider()
            Text(plan.title).bold()
            Text(plan.detail).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(trusted ? "完成" : "跳过", action: onDismiss)
                    .buttonStyle(KOKLinkButtonStyle()).keyboardShortcut(.cancelAction)
                Text(OnboardingCopy.permissionNote).font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
                Spacer()
                if trusted { sampleButton(plan).buttonStyle(KOKPrimaryButtonStyle()) }
                else { sampleButton(plan).buttonStyle(KOKSubtleButtonStyle()) }
            }
        }
        .font(KOKType.label).foregroundStyle(KOKColor.ink)
        .padding(24)
        .frame(width: OnboardingCopy.windowSize.width, height: OnboardingCopy.windowSize.height)
        .background(KOKColor.surface)
        .onChange(of: conflict, initial: true) { _, blocked in
            alternative = blocked ? hotKeys.suggestedAlternative(for: .translate) : nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .task(id: waiting) {
            guard waiting else { return }
            for _ in 0..<60 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                refresh()
                if trusted { return }
            }
            waiting = false
        }
    }

    private func sampleButton(_ plan: OnboardingCopy.Plan) -> some View {
        Button(plan.primaryTitle) {
            switch plan.primaryAction {
            case .addService: onOpenSettings(.models)
            case .trySample: onTrySample?()
            }
        }.disabled(plan.primaryAction == .trySample && onTrySample == nil)
    }

    private func refresh() {
        let granted = Permissions.accessibilityTrusted
        if granted && !trusted { VoiceShortcutManager.shared.ensureRunning() }
        trusted = granted
        if granted { waiting = false }
        voiceReady = Permissions.voicePermissionSatisfied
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
}

enum OnboardingCopy {
    struct Plan: Equatable {
        enum PrimaryAction: Equatable {
            case addService
            case trySample
        }

        let title: String
        let detail: String
        let primaryTitle: String
        let primaryAction: PrimaryAction
    }

    static let usageHeading = "以后还可以"
    static let followUpHint = "译文出现后，在卡片上可继续追问"
    static let permissionNote = "权限可稍后在设置中开启。"
    static let occupiedShortcutHint = "选中翻译的快捷键被占用。"
    static let missingShortcutHint = "选中翻译还没有快捷键。"
    static let openShortcutSettingsTitle = "设置快捷键"

    static func plan(hasService: Bool) -> Plan {
        guard hasService else {
            return Plan(
                title: "先添加一个翻译服务",
                detail: "添加或启用一个翻译服务，就能开始翻译。",
                primaryTitle: "添加服务",
                primaryAction: .addService
            )
        }
        return Plan(
            title: "先试一句翻译",
            detail: "点击「翻译示例」只会将“\(sampleText)”发给当前翻译服务。",
            primaryTitle: "翻译示例",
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
