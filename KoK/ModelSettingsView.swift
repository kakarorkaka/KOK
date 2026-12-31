import SwiftUI

/// 首屏只展示两项基础能力；展开后再查看服务选择、配置与实际使用它们的动作。
struct ModelUsageCard: View {
    var body: some View {
        SettingsCard {
            VStack(spacing: 0) {
                TextCapabilitySection()
                SettingsRowDivider()
                VoiceCapabilitySection()
            }
        }
    }
}

private struct ChatServiceRow: View {
    @ObservedObject private var manager = EngineManager.shared

    var body: some View {
        ServiceSelectionRow("提问", value: ModelSummary.serviceName(for: manager.selectedChatEngine, in: manager)) {
            EngineMenuContent(groups: manager.engineGroups(chatOnly: true), selectedId: manager.selectedChatEngine?.id) {
                manager.selectChatEngine(id: $0)
            }
        }
    }
}

/// 服务设置里的整行跳转：沿用普通行的排版，整行可点，键盘聚焦时显示焦点框。
private struct ServiceSettingsNavigationRow<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let accessibilityValue: String
    let accessibilityHint: String
    let action: () -> Void
    private let trailing: Trailing

    @State private var hovering = false
    @FocusState private var focused: Bool

    init(
        _ title: String,
        subtitle: String? = nil,
        accessibilityValue: String,
        accessibilityHint: String,
        action: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.accessibilityValue = accessibilityValue
        self.accessibilityHint = accessibilityHint
        self.action = action
        self.trailing = trailing()
    }

    var body: some View {
        Button(action: action) {
            SettingsRow(title, subtitle: subtitle) { trailing }
                .background(
                    hovering ? KOKColor.hoverFill : Color.clear,
                    in: RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .focused($focused)
        .focusEffectDisabled()
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
                    .stroke(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .onHover { hovering = $0 }
        .kokAnimation(KOKMotion.feedback, value: hovering)
        .accessibilityLabel(title)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(accessibilityHint)
    }
}

struct LLMProvidersCard: View {
    @ObservedObject private var manager = EngineManager.shared
    @State private var editing: Provider?
    @State private var adding = false
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader(
                "服务商",
                hint: "\(manager.providers.count) 个",
                actionTitle: "添加服务商…"
            ) { adding = true }
            if manager.providers.contains(where: { $0.isBuiltIn && $0.isEnabled }) {
                BuiltinQuotaBanner { adding = true }
            }
            SettingsCard {
                VStack(spacing: 0) {
                    ServiceSettingsNavigationRow(
                        "服务商与密钥",
                        subtitle: "接口地址、模型与 API Key",
                        accessibilityValue: "\(manager.providers.count) 个服务商，\(expanded ? "已展开" : "已收起")",
                        accessibilityHint: "显示或收起接口地址、模型与 API Key 设置",
                        action: { expanded.toggle() }
                    ) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(KOKColor.inkMuted)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }

                    if expanded {
                        ForEach(Array(manager.providers.enumerated()), id: \.element.id) { _, provider in
                            SettingsRowDivider()
                            ProviderStatusRow(
                                provider: provider,
                                engines: manager.engines.filter { engine in
                                    provider.models.contains { $0.id == engine.id }
                                }
                            ) {
                                editing = provider
                            }
                        }
                    }
                }
            }
            if expanded {
                SettingsNote("测试会发送固定消息，可能消耗额度。连接记录仅存于本机。")
            }
        }
        .kokAnimation(KOKMotion.layout, value: expanded)
        .sheet(item: $editing) { provider in
            ProviderManagerView(initialProviderID: provider.id, onClose: { editing = nil })
                .frame(minWidth: 900, minHeight: 580)
        }
        .sheet(isPresented: $adding) {
            AddProviderSheet { manager.addProvider($0) }
        }
    }
}

// MARK: - 语言配置

/// 识别语言：只影响「系统（本机）」识别；云端识别会自己判断语种。
struct LanguageCard: View {
    @AppStorage("voice_locale") private var voiceLocale = VoiceLocale.chinese.rawValue

    var body: some View {
        SettingsCard {
            SettingsRow("识别语言") {
                Picker("", selection: $voiceLocale) {
                    ForEach(VoiceLocale.allCases) { locale in
                        Text(locale.title).tag(locale.rawValue)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .accessibilityLabel("识别语言")
                .onChange(of: voiceLocale) { _, newValue in
                    VoiceInputService.prewarmVoiceModel(localeIdentifier: newValue)
                }
            }
        }
    }
}

// MARK: - 语音配置

struct VoiceModelCard: View {
    @AppStorage(VoiceRecognitionSettings.backendKey) private var recognitionBackend = VoiceRecognitionBackend.builtinHyASR.rawValue

    private var backend: VoiceRecognitionBackend {
        VoiceRecognitionBackend(rawValue: recognitionBackend) ?? .builtinHyASR
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if backend != .builtinHyASR { SettingsSectionHeader("语音识别") }
            VoiceRecognitionConfiguration()
        }
    }
}

/// 识别后端的细节：只有选中腾讯云或系统识别时才出现。
/// 「服务」页与「语音输入」任务页共用，状态仍由现有 UserDefaults 与安全存储持有。
struct VoiceRecognitionConfiguration: View {
    @AppStorage(VoiceRecognitionSettings.backendKey) private var recognitionBackend = VoiceRecognitionBackend.builtinHyASR.rawValue

    /// 腾讯云凭据走安全存储，不放在 UserDefaults 里。
    @State private var tencentAppID = ""
    @State private var tencentSecretID = ""
    @State private var tencentSecretKey = ""

    private var backend: VoiceRecognitionBackend {
        VoiceRecognitionBackend(rawValue: recognitionBackend) ?? .builtinHyASR
    }

    private var tencentConfigured: Bool {
        !tencentAppID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !tencentSecretID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !tencentSecretKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Group {
            if backend == .tencentHyASR {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsCard {
                        VStack(spacing: 0) {
                            SettingsFieldRow("AppID") {
                                SettingsTextField(text: $tencentAppID)
                                    .accessibilityLabel("腾讯云 AppID")
                            }
                            SettingsRowDivider()
                            SettingsFieldRow("SecretID") {
                                SettingsTextField(text: $tencentSecretID)
                                    .accessibilityLabel("腾讯云 SecretID")
                            }
                            SettingsRowDivider()
                            SettingsFieldRow("SecretKey") {
                                SettingsTextField(text: $tencentSecretKey, isSecure: true)
                                    .accessibilityLabel("腾讯云 SecretKey")
                            }
                        }
                    }
                    SettingsNote("需开通实时语音识别并授权调用，费用由腾讯云收取。")
                    if !tencentConfigured {
                        SettingsNote("腾讯云凭据不完整，无法识别语音。")
                    }
                }
            } else if backend == .system {
                LanguageCard()
            }
        }
        .onChange(of: backend, initial: true) { _, newBackend in
            if newBackend == .tencentHyASR { loadTencentCredentials() }
        }
        .onChange(of: tencentAppID) { _, _ in persistTencentCredentials() }
        .onChange(of: tencentSecretID) { _, _ in persistTencentCredentials() }
        .onChange(of: tencentSecretKey) { _, _ in persistTencentCredentials() }
    }

    private func loadTencentCredentials() {
        let credentials = SecureCredentials.shared
        tencentAppID = credentials.value(for: CredentialAccount.tencentAppID, legacyKey: VoiceRecognitionSettings.tencentAppIDKey) ?? ""
        tencentSecretID = credentials.value(for: CredentialAccount.tencentSecretID, legacyKey: VoiceRecognitionSettings.tencentSecretIDKey) ?? ""
        tencentSecretKey = credentials.value(for: CredentialAccount.tencentSecretKey, legacyKey: VoiceRecognitionSettings.tencentSecretKeyKey) ?? ""
    }

    private func persistTencentCredentials() {
        VoiceRecognitionSettings.setTencentConfiguration(
            appID: tencentAppID,
            secretID: tencentSecretID,
            secretKey: tencentSecretKey
        )
    }
}

/// 启用 / 停用语音输入：开关而不是快捷键行里的按钮，保持各行形状一致。
struct VoiceInputEnableRow: View {
    @ObservedObject private var shortcuts = VoiceShortcutManager.shared
    @State private var issue: String?

    private var binding: Binding<Bool> {
        Binding(
            get: { shortcuts.shortcut.isEnabled },
            set: { enabled in
                switch shortcuts.setEnabled(enabled) {
                case .applied: issue = nil
                case .rejected(let reason): issue = reason
                case .conflict(let other): issue = "快捷键已用于「\(other.title)」，请重新录制"
                }
            }
        )
    }

    var body: some View {
        SettingsToggleRow("启用语音输入", subtitle: issue, isOn: binding)
            .onChange(of: shortcuts.shortcut) { _, _ in issue = nil }
    }
}

// MARK: - 语音输入行为

struct VoiceBehaviorCard: View {
    @AppStorage("voice_typing_fn_mode") private var voiceTypingFnMode = VoiceTypingController.FnMode.toggle.rawValue
    @AppStorage("voice_typing_polish") private var voiceTypingPolish = true
    @AppStorage("voice_typing_app_tone") private var voiceTypingAppTone = true
    @AppStorage("voice_typing_disable_thinking") private var disableThinking = true
    @AppStorage(VoicePolishLevel.defaultsKey) private var polishLevelRaw = VoicePolishLevel.standard.rawValue

    @ObservedObject private var voiceShortcuts = VoiceShortcutManager.shared

    var body: some View {
        SettingsCard {
            VStack(spacing: 0) {
                VoiceInputEnableRow()
                SettingsRowDivider()
                VoiceInputShortcutRow(title: "快捷键")

                if voiceShortcuts.shortcut.isEnabled {
                    SettingsRowDivider()
                    SettingsRow("触发方式") {
                        Picker("", selection: $voiceTypingFnMode) {
                            ForEach(VoiceTypingController.FnMode.allCases) { mode in
                                Text(mode.title).tag(mode.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 225)
                        .accessibilityLabel("语音输入触发方式")
                    }
                }

                SettingsRowDivider()
                SettingsToggleRow(
                    "自动整理",
                    subtitle: "关闭后直接输入识别结果",
                    isOn: $voiceTypingPolish
                )

                if voiceTypingPolish {
                    SettingsRowDivider()
                    SettingsRow(
                        "整理力度",
                        subtitle: VoicePolishLevel(rawValue: polishLevelRaw)?.detail
                            ?? VoicePolishLevel.standard.detail
                    ) {
                        Picker("", selection: $polishLevelRaw) {
                            ForEach(VoicePolishLevel.allCases) { level in
                                Text(level.title).tag(level.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                        .accessibilityLabel("整理力度")
                    }

                    SettingsRowDivider()
                    SettingsToggleRow("根据应用调整语气", isOn: $voiceTypingAppTone)

                    SettingsRowDivider()
                    DisclosureGroup("更多整理选项") {
                        SettingsToggleRow(
                            "整理时关闭思考模式",
                            subtitle: "仅限 DeepSeek 官方接口",
                            isOn: $disableThinking
                        )
                    }
                    .font(KOKType.label).padding(.horizontal, KOKSettings.rowPaddingH).padding(.vertical, 10)
                }
            }
        }
        .kokAnimation(KOKMotion.layout, value: voiceTypingPolish)
        .kokAnimation(KOKMotion.layout, value: voiceShortcuts.shortcut.isEnabled)
    }
}

// MARK: - 语音提问

struct VoiceChatCard: View {
    @AppStorage("voice_chat_auto_send") private var voiceChatAutoSend = true

    var body: some View {
        SettingsCard {
            SettingsToggleRow(
                "识别后直接发送",
                subtitle: "关闭后需确认发送",
                isOn: $voiceChatAutoSend
            )
        }
    }
}

// MARK: - 基础能力

private enum KoKCapabilityCopy {
    static let textDefault = "DeepSeek 4.1 Flash"
    static let voiceDefault = "Hy-ASR"
    static let relayNote = "动作默认使用这里的服务。内置模型由 KoK 调度，实际版本可能调整。"
}

private struct TextCapabilitySection: View {
    @ObservedObject private var manager = EngineManager.shared
    @ObservedObject private var actionStore = ActionStore.shared
    @ObservedObject private var keys = HotKeyManager.shared
    @ObservedObject private var dictation = VoiceShortcutManager.shared
    @ObservedObject private var voiceActionStore = VoiceActionStore.shared
    @AppStorage("voice_typing_polish") private var polish = true
    @State private var expanded = false

    private var summary: (value: String, detail: String) {
        let chatEngine = manager.selectedChatEngine
        let translationEngine = manager.selectedEngine
        let cleanupEngine = polish ? manager.voiceCleanupEngine : nil
        let activeEngines = [chatEngine, translationEngine, cleanupEngine].compactMap { $0 }
        let thirdPartyEngines = activeEngines.filter { !isBuiltIn($0) }

        guard !activeEngines.isEmpty else {
            return ("未选择", "展开选择文字服务")
        }
        guard let primaryEngine = thirdPartyEngines.first else {
            return (KoKCapabilityCopy.textDefault, "KoK 内置 · 翻译、提问和文字整理")
        }

        let cleanupText = polish
            ? (manager.voiceCleanupEngineId == nil ? "跟随提问" : displayName(for: manager.voiceCleanupEngine))
            : "关闭"
        let detail = "当前选择：提问 \(displayName(for: chatEngine)) · 翻译 \(displayName(for: translationEngine)) · 语音整理 \(cleanupText)"
        return (displayName(for: primaryEngine), detail)
    }

    private var usages: [CapabilityActionUsage] {
        let currentService = VoiceActionBinding.serviceID(manager.selectedChatEngine)
        let textActions = actionStore.actions
            .filter { !$0.isLocal && $0.isEnabled }
            .map { action in
                CapabilityActionUsage(
                    id: "text-\(action.id.uuidString)",
                    name: action.name,
                    kind: "文字动作",
                    shortcut: action.shortcut?.displayString,
                    needsReview: false
                )
            }
        let voiceActions = voiceActionStore.items
            .filter { $0.enabled && $0.plan.requiresModel }
            .map { item in
                CapabilityActionUsage(
                    id: "voice-\(item.id.uuidString)",
                    name: item.name,
                    kind: "语音动作 · 含文字生成",
                    shortcut: item.shortcut?.displayString,
                    needsReview: item.service != currentService
                )
            }
        var builtins = [HotKeyAction.translate, .chat].compactMap { action -> CapabilityActionUsage? in
            guard !keys.disabledActions.contains(action) else { return nil }
            return CapabilityActionUsage(id: action.rawValue, name: action == .translate ? "划词翻译" : "选中提问",
                kind: action == .translate ? "翻译服务" : "提问服务",
                shortcut: keys.shortcut(for: action)?.displayString, needsReview: false)
        }
        if polish && dictation.shortcut.isEnabled {
            builtins.append(CapabilityActionUsage(id: "voice-cleanup", name: "语音输入", kind: "自动整理",
                shortcut: dictation.shortcut.displayString, needsReview: false))
        }
        return builtins + textActions + voiceActions
    }

    var body: some View {
        VStack(spacing: 0) {
            ServiceSettingsNavigationRow(
                "文字理解与生成 · \(summary.value)",
                subtitle: summary.detail,
                accessibilityValue: "\(summary.value)，\(summary.detail)",
                accessibilityHint: expanded ? "收起文字服务、配置与动作" : "展开查看文字服务、配置与使用这些服务的动作",
                action: { expanded.toggle() }
            ) {
                CapabilityChevron(expanded: expanded)
            }

            if expanded {
                SettingsRowDivider()
                CapabilityGroupLabel("当前使用的服务")
                ChatServiceRow()
                SettingsRowDivider()
                TranslationServiceRow()
                SettingsRowDivider()
                VoiceCleanupServiceRow()
                SettingsRowDivider()
                CapabilityGroupLabel("使用文字服务的动作")
                CapabilityActionList(usages: usages, emptyText: "没有启用中的文字动作")
            }
        }
        .kokAnimation(KOKMotion.layout, value: expanded)
    }

    private func isBuiltIn(_ engine: EngineConfig) -> Bool {
        manager.provider(containingModel: engine.id)?.isBuiltIn == true
    }

    private func displayName(for engine: EngineConfig?) -> String {
        guard let engine else { return "未选择" }
        if isBuiltIn(engine) { return KoKCapabilityCopy.textDefault }
        return ModelSummary.serviceName(for: engine, in: manager)
    }
}

private struct VoiceCapabilitySection: View {
    @AppStorage(VoiceRecognitionSettings.backendKey) private var recognitionBackend = VoiceRecognitionBackend.builtinHyASR.rawValue
    @ObservedObject private var voiceActionStore = VoiceActionStore.shared
    @ObservedObject private var voiceShortcuts = VoiceShortcutManager.shared
    @State private var expanded = false

    private var backend: VoiceRecognitionBackend {
        VoiceRecognitionBackend(rawValue: recognitionBackend) ?? .builtinHyASR
    }

    private var summary: (value: String, detail: String) {
        switch backend {
        case .builtinHyASR:
            return (KoKCapabilityCopy.voiceDefault, "KoK 内置 · 录音直传腾讯云")
        case .tencentHyASR:
            return ("腾讯云语音识别（你的账号）", "当前实际选择 · 录音直传腾讯云")
        case .system:
            return ("系统识别", "录音由 macOS 语音服务处理")
        }
    }

    private var voiceShortcutStatus: String {
        voiceShortcuts.shortcut.isEnabled
            ? "当前快捷键：\(voiceShortcuts.shortcut.displayString)"
            : "已停用"
    }

    private var usages: [CapabilityActionUsage] {
        voiceActionStore.items
            .filter(\.enabled)
            .map { item in
                CapabilityActionUsage(
                    id: "voice-\(item.id.uuidString)",
                    name: item.name,
                    kind: item.plan.requiresModel ? "语音动作 · 含文字生成" : "语音动作 · 仅语音识别",
                    shortcut: item.shortcut?.displayString,
                    needsReview: item.backend != backend.rawValue || item.shortcut == nil
                )
            }
    }

    var body: some View {
        VStack(spacing: 0) {
            ServiceSettingsNavigationRow(
                "语音识别 · \(summary.value)",
                subtitle: summary.detail,
                accessibilityValue: "\(summary.value)，\(summary.detail)",
                accessibilityHint: expanded ? "收起语音服务、配置与动作" : "展开查看语音服务、配置与使用语音识别的动作",
                action: { expanded.toggle() }
            ) {
                CapabilityChevron(expanded: expanded)
            }

            if expanded {
                SettingsRowDivider()
                VoiceRecognitionSelectionRow()
                if backend != .builtinHyASR {
                    SettingsRowDivider()
                    if backend == .tencentHyASR {
                        CapabilityGroupLabel("腾讯云账号")
                    }
                    VoiceRecognitionConfiguration()
                }
                SettingsRowDivider()
                CapabilityGroupLabel("内置语音输入")
                ServiceSettingsNavigationRow(
                    "语音输入与快捷键",
                    subtitle: voiceShortcutStatus,
                    accessibilityValue: voiceShortcutStatus,
                    accessibilityHint: "打开语音输入设置",
                    action: { SettingsRouter.shared.task = .voiceInput }
                ) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(KOKAccent.strong)
                }
                SettingsRowDivider()
                CapabilityGroupLabel("使用语音识别的语音动作")
                CapabilityActionList(usages: usages, emptyText: "没有启用中的语音动作")
            }
        }
        .kokAnimation(KOKMotion.layout, value: expanded)
    }
}

private struct CapabilityChevron: View {
    let expanded: Bool

    var body: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(KOKColor.inkMuted)
            .rotationEffect(.degrees(expanded ? 180 : 0))
    }
}

private struct CapabilityGroupLabel: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(KOKType.caption.weight(.semibold))
            .foregroundStyle(KOKColor.inkMuted)
            .padding(.horizontal, KOKSettings.rowPaddingH)
            .padding(.top, 10)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CapabilityActionUsage: Identifiable {
    let id: String
    let name: String
    let kind: String
    let shortcut: String?
    let needsReview: Bool
}

private struct CapabilityActionList: View {
    let usages: [CapabilityActionUsage]
    let emptyText: String

    var body: some View {
        if usages.isEmpty {
            SettingsRawRow(verticalPadding: 12) {
                Text(emptyText)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkMuted)
            }
        } else {
            ForEach(Array(usages.enumerated()), id: \.element.id) { index, usage in
                if index > 0 { SettingsRowDivider() }
                SettingsRow(usage.name, subtitle: usage.kind) {
                    VStack(alignment: .trailing, spacing: 2) {
                        if usage.needsReview {
                            Text("需重新核对")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.warning)
                        }
                        Text(usage.shortcut ?? "未设快捷键")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkMuted)
                    }
                }
            }
        }
    }
}

// MARK: - 服务

struct ModelConfigPage: View {
    @State private var advancedExpanded = false

    var body: some View {
        SettingsPage(SettingsTab.models.title) {
            SettingsSectionHeader("KoK AI")
            ModelUsageCard()
            SettingsNote(KoKCapabilityCopy.relayNote)

            SettingsSectionHeader("本机能力")
            SettingsCard {
                SettingsRow("屏幕文字识别", subtitle: "从截图中提取文字") { Text("macOS").foregroundStyle(.secondary) }
                SettingsRowDivider()
                SettingsRow("朗读选中文字") { Text("系统语音").foregroundStyle(.secondary) }
            }
            SettingsSectionHeader("更多")
            SettingsCard {
                ServiceSettingsNavigationRow(
                    "服务商、账号与高级选项",
                    subtitle: "接口地址、模型与 API Key，以及语音提问和自定义提示词",
                    accessibilityValue: advancedExpanded ? "已展开" : "已收起",
                    accessibilityHint: "显示或收起服务商、账号与高级选项",
                    action: { advancedExpanded.toggle() }
                ) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(KOKColor.inkMuted)
                        .rotationEffect(.degrees(advancedExpanded ? 180 : 0))
                }
            }
            .kokAnimation(KOKMotion.layout, value: advancedExpanded)

            if advancedExpanded {
                LLMProvidersCard()
                SettingsSectionHeader("语音提问")
                VoiceChatCard()
                DisclosureGroup("自定义提示词") {
                    PromptSettingsContent()
                }
                .font(KOKType.control)
                .padding(.horizontal, KOKSettings.rowPaddingH)
                .padding(.top, 18)
            }
        }
        .keepsVoiceInputShortcutRunning()
    }
}
