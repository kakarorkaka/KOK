import SwiftUI

/// 在用途旁直接切换服务；模型列表与密钥等配置仅在管理服务时展开。
struct ModelUsageCard: View {
    var body: some View {
        SettingsCard {
            TranslationServiceRow()
            SettingsRowDivider()
            ChatServiceRow()
            SettingsRowDivider()
            VoiceRecognitionSelectionRow()
            SettingsRowDivider()
            VoiceCleanupServiceRow()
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

// MARK: - 服务

struct ModelConfigPage: View {
    @ObservedObject private var voiceShortcuts = VoiceShortcutManager.shared

    private var voiceShortcutStatus: String {
        voiceShortcuts.shortcut.isEnabled
            ? "当前快捷键：\(voiceShortcuts.shortcut.displayString)"
            : "已停用"
    }

    var body: some View {
        SettingsPage(SettingsTab.models.title) {
            SettingsSectionHeader("当前服务")
            ModelUsageCard()

            LLMProvidersCard()

            VoiceModelCard()

            SettingsSectionHeader("语音输入")
            SettingsCard {
                ServiceSettingsNavigationRow(
                    "快捷键与文字整理",
                    subtitle: voiceShortcutStatus,
                    accessibilityValue: voiceShortcutStatus,
                    accessibilityHint: "打开快捷键与文字整理设置",
                    action: { SettingsRouter.shared.task = .voiceInput }
                ) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(KOKAccent.strong)
                }
            }

            SettingsSectionHeader("语音提问")
            VoiceChatCard()

            DisclosureGroup("自定义提示词") {
                PromptSettingsContent()
            }
            .font(KOKType.control)
            .padding(.horizontal, KOKSettings.rowPaddingH)
            .padding(.top, 18)
        }
        .keepsVoiceInputShortcutRunning()
    }
}
