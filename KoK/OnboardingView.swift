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
                KOKBrandMark(size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("选中内容，说出你的想法")
                        .font(KOKType.display)
                        .accessibilityAddTraits(.isHeader)
                    Text("KoK  ·  AI where you work")
                        .font(KOKType.label)
                        .foregroundStyle(KOKColor.inkSecondary)
                }
                Spacer(minLength: 4)
                if let onActions {
                    Button("探索动作", action: onActions).buttonStyle(KOKSubtleButtonStyle())
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    usageNote
                    shortcutRemediation
                    permissions
                }
            }
            .scrollBounceBehavior(.basedOnSize)

            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(plan.title).font(KOKType.control)
                Text(plan.detail).foregroundStyle(KOKColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Button(trusted ? "完成" : "稍后设置", action: onDismiss)
                    .buttonStyle(KOKLinkButtonStyle()).keyboardShortcut(.cancelAction)
                Spacer()
                sampleButton(plan).buttonStyle(KOKPrimaryButtonStyle())
            }
        }
        .font(KOKType.label)
        .foregroundStyle(KOKColor.ink)
        .padding(22)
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
        VStack(alignment: .leading, spacing: 9) {
            if voiceShortcuts.smartFn {
                gesture("点按", key: "Fn", action: "听写", detail: "在输入框里说话，再按一次结束。")
                gesture("按住", key: "Fn", action: "问 AI", detail: "划词或指向图片，说出要求后松开。")
            } else if voiceShortcuts.shortcut.isEnabled {
                gesture("使用", key: voiceShortcuts.shortcut.displayString,
                        action: "听写", detail: "在输入框里说话，整理后写回光标处。")
            } else {
                Text(OnboardingCopy.dictationHint(shortcut: "", enabled: false))
                    .foregroundStyle(KOKColor.inkSecondary)
            }
            if let key = hotKeys.questionKeyLabel {
                gesture("点按", key: key, action: "打字提问", detail: "确认带入的文字或图片，回车发送。")
            }
            if let key = hotKeys.shortcut(for: .translate)?.displayString, !conflict,
               !hotKeys.disabledActions.contains(.translate) {
                gesture("点按", key: key, action: "翻译", detail: "选中文字，看到译文后可继续追问。")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: KOKRadius.card))
    }

    private func gesture(_ press: String, key: String, action: String, detail: String) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Text(press).foregroundStyle(KOKColor.inkSecondary)
                KOKShortcutKeys(shortcut: key)
            }
            .frame(minWidth: 83, alignment: .leading)
            Text(action).font(KOKType.control).frame(width: 68, alignment: .leading)
            Text(detail).font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(press) \(key) \(action)，\(detail)")
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("使用权限").font(KOKType.control)
                Text(OnboardingCopy.permissionNote).font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
            }
            permission("辅助功能", icon: "accessibility", detail: "读取选中文字，把结果写回原来的应用。",
                       granted: trusted, button: waiting ? "重新打开设置" : "打开系统设置") {
                waiting = true
                Permissions.grantAccessibility()
            }
            permission(VoiceInputService.requiresSpeechPermission ? "麦克风与语音识别" : "麦克风",
                       icon: "mic", detail: "语音交给所选识别服务，文字由所选模型整理。",
                       granted: voiceReady, button: Permissions.voiceSettingsRequired ? "打开系统设置" : "开启") {
                requestingVoice = true
                Task {
                    await Permissions.grantVoice()
                    requestingVoice = false
                    refresh()
                }
            }
            .disabled(requestingVoice)
        }
        .padding(.horizontal, 4)
    }

    private func permission(_ title: String, icon: String, detail: String, granted: Bool,
                            button: String, request: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(KOKType.title).frame(width: 20)
                .foregroundStyle(KOKColor.inkSecondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(KOKType.control)
                Text(detail).font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted {
                Label("已开启", systemImage: "checkmark.circle.fill").foregroundStyle(KOKColor.success)
            } else {
                Button(button, action: request).buttonStyle(KOKSubtleButtonStyle())
                    .accessibilityLabel("\(title)，\(button)")
            }
        }
        .kokAnimation(KOKMotion.state, value: granted)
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
        } else if conflict || hotKeys.disabledActions.contains(.translate) || hotKeys.shortcut(for: .translate) == nil {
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

    static func dictationHint(shortcut: String, enabled: Bool, smartFn: Bool = false) -> String {
        guard enabled, !shortcut.isEmpty, shortcut != "未设置" else {
            return "听写快捷键未启用，可在设置中开启"
        }
        if smartFn { return "点按 Fn 听写，按住 Fn 问 AI" }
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
