import SwiftUI

/// 在用途旁直接切换服务；模型列表与密钥等配置仅在管理服务时展开。
struct ModelUsageCard: View {
    @ObservedObject private var manager = EngineManager.shared
    @AppStorage(VoiceRecognitionSettings.backendKey) private var recognitionBackend = VoiceRecognitionBackend.builtinHyASR.rawValue
    @AppStorage("voice_typing_polish") private var polish = true

    private var backend: VoiceRecognitionBackend {
        VoiceRecognitionBackend(rawValue: recognitionBackend) ?? .builtinHyASR
    }

    var body: some View {
        SettingsCard {
            usageRow("翻译", value: name(manager.selectedEngine)) {
                EngineMenuContent(groups: manager.engineGroups(chatOnly: false), selectedId: manager.selectedEngine?.id) {
                    manager.selectEngine(id: $0)
                }
            }
            SettingsRowDivider()
            usageRow("提问", value: name(manager.selectedChatEngine)) {
                EngineMenuContent(groups: manager.engineGroups(chatOnly: true), selectedId: manager.selectedChatEngine?.id) {
                    manager.selectChatEngine(id: $0)
                }
            }
            SettingsRowDivider()
            usageRow("语音识别", value: backend == .system ? "系统识别" : ModelSummary.voiceRecognitionName(backend),
                     subtitle: backend.sendsAudioToCloud ? "录音直传腾讯云" : "由 macOS 处理") {
                ForEach(VoiceRecognitionBackend.allCases) { item in
                    Button { recognitionBackend = item.rawValue } label: {
                        Text(item.title)
                        if item == backend { Image(systemName: "checkmark") }
                    }
                }
            }
            SettingsRowDivider()
            usageRow("语音整理", value: polish ? (manager.voiceCleanupEngineId == nil ? "跟随提问" : name(manager.voiceCleanupEngine)) : "关闭") {
                Button("关闭") { polish = false }
                Button("跟随提问") {
                    manager.selectVoiceCleanupEngine(id: nil)
                    polish = true
                }
                Divider()
                EngineMenuContent(groups: manager.engineGroups(chatOnly: true), selectedId: polish ? manager.voiceCleanupEngineId : nil) {
                    manager.selectVoiceCleanupEngine(id: $0)
                    polish = true
                }
            }
        }
    }

    private func name(_ engine: EngineConfig?) -> String {
        guard let engine else { return "未选择" }
        guard let provider = manager.provider(containingModel: engine.id) else { return engine.name }
        if provider.isBuiltIn || provider.name == engine.name { return provider.name }
        return "\(provider.name) · \(engine.name)"
    }

    private func usageRow<Content: View>(
        _ title: String, value: String, subtitle: String? = nil,
        @ViewBuilder menu: () -> Content
    ) -> some View {
        SettingsRow(title, subtitle: subtitle) {
            Menu(value) { menu() }
                .menuStyle(.borderlessButton)
                .tint(KOKColor.ink)
                .lineLimit(1)
                .frame(maxWidth: 250, alignment: .trailing)
                .help("更换\(title)服务，当前为\(value)")
                .accessibilityLabel("更换\(title)服务，当前为\(value)")
        }
    }
}

struct LLMProvidersCard: View {
    @ObservedObject private var manager = EngineManager.shared
    @State private var editing: Provider?
    @State private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("服务商", actionTitle: "添加服务商…") { adding = true }
            if manager.providers.contains(where: { $0.isBuiltIn && $0.isEnabled }) {
                BuiltinQuotaBanner { adding = true }
            }
            SettingsCard {
                ForEach(manager.providers) { provider in
                    if provider.id != manager.providers.first?.id { SettingsRowDivider() }
                    ProviderStatusRow(provider: provider,
                                      engines: manager.engines.filter { engine in provider.models.contains { $0.id == engine.id } }) {
                        editing = provider
                    }
                }
            }
            SettingsNote("测试会发送固定消息，可能消耗额度。连接记录仅存于本机。")
        }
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
        VStack(alignment: .leading, spacing: 0) {
            if backend != .builtinHyASR { SettingsSectionHeader("语音识别") }
            if backend == .tencentHyASR {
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

    private var binding: Binding<Bool> {
        Binding(
            get: { shortcuts.shortcut.isEnabled },
            set: { _ = shortcuts.setEnabled($0) }
        )
    }

    var body: some View {
        SettingsToggleRow("启用语音输入", isOn: binding)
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
                    "整理语音输入",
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
                    SettingsToggleRow("按目标 App 调整语气", isOn: $voiceTypingAppTone)

                    SettingsRowDivider()
                    SettingsToggleRow(
                        "整理时关闭思考模式",
                        subtitle: "仅限 DeepSeek 官方接口",
                        isOn: $disableThinking
                    )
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

    var body: some View {
        SettingsPage(SettingsTab.models.title) {
            SettingsSectionHeader("当前服务")
            ModelUsageCard()

            LLMProvidersCard()

            VoiceModelCard()

            SettingsSectionHeader(
                "语音输入",
                hint: voiceShortcuts.shortcut.isEnabled ? "快捷键 \(voiceShortcuts.shortcut.displayString)" : "已停用"
            )
            VoiceBehaviorCard()

            SettingsSectionHeader("语音提问")
            VoiceChatCard()

            DisclosureGroup("自定义提示词") {
                PromptSettingsContent()
            }
            .font(KOKType.control)
            .padding(.horizontal, KOKSettings.rowPaddingH)
            .padding(.top, 18)
        }
        .onAppear {
            VoiceShortcutManager.shared.ensureRunning()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            VoiceShortcutManager.shared.ensureRunning()
        }
    }
}
