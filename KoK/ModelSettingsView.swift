//
//  ModelSettingsView.swift
//  KoK
//
//  「模型」页：底层只有两类模型——大语言模型（翻译 / AI 整理 / AI 问答）和语音模型（ASR）。
//  以前它们被拆在「语音」「服务」「高级」三页里互相重复，现在按模型归类收进一页：
//  当前使用 → 大语言模型 → 语音模型 → 语音输入行为 → 语音提问 → 提示词。
//
//  重活（服务商与凭据）仍然单独放进一个 sheet：它是「管理」任务，不该占掉主页面。
//

import SwiftUI

// MARK: - 当前使用

/// 四个用途各一行：现在用的是什么 + 「更换」。小白看结论，进阶用户直接换。
struct ModelUsageCard: View {
    @ObservedObject private var manager = EngineManager.shared
    @AppStorage(VoiceRecognitionSettings.backendKey) private var recognitionBackend = VoiceRecognitionBackend.builtinHyASR.rawValue

    var body: some View {
        SettingsCard {
            VStack(spacing: 0) {
                usageRow(
                    title: "翻译",
                    value: line(for: manager.selectedEngine).value,
                    subtitle: line(for: manager.selectedEngine).subtitle
                ) {
                    ForEach(manager.engineGroups(chatOnly: false)) { group in
                        Section(group.providerName) {
                            ForEach(group.engines) { option in
                                Button(option.name) { manager.selectEngine(id: option.id) }
                            }
                        }
                    }
                }

                SettingsRowDivider()
                usageRow(
                    title: "AI 问答",
                    value: line(for: manager.selectedChatEngine).value,
                    subtitle: line(for: manager.selectedChatEngine).subtitle
                ) {
                    ForEach(manager.engineGroups(chatOnly: true)) { group in
                        Section(group.providerName) {
                            ForEach(group.engines) { option in
                                Button(option.name) { manager.selectChatEngine(id: option.id) }
                            }
                        }
                    }
                }

                SettingsRowDivider()
                usageRow(
                    title: "AI 整理话术",
                    value: line(for: manager.voiceCleanupEngine).value,
                    subtitle: manager.voiceCleanupEngineId == nil
                        ? "跟随 AI 问答的模型"
                        : line(for: manager.voiceCleanupEngine).subtitle
                ) {
                    Section {
                        Button("跟随 AI 问答的模型") { manager.selectVoiceCleanupEngine(id: nil) }
                    }
                    ForEach(manager.engineGroups(chatOnly: true)) { group in
                        Section(group.providerName) {
                            ForEach(group.engines) { option in
                                Button(option.name) { manager.selectVoiceCleanupEngine(id: option.id) }
                            }
                        }
                    }
                }

                SettingsRowDivider()
                usageRow(
                    title: "语音识别",
                    value: ModelSummary.voiceRecognitionName(VoiceRecognitionSettings.backend),
                    subtitle: VoiceRecognitionSettings.backend.sendsAudioToCloud ? "录音会发送到腾讯云" : "在本机完成"
                ) {
                    ForEach(VoiceRecognitionBackend.allCases) { backend in
                        Button(backend.title) { recognitionBackend = backend.rawValue }
                    }
                }
            }
        }
    }

    /// 内置服务只显示「KoK 内置」，不把上游模型名摆给用户；自己配的才显示模型名 + 服务商。
    private func line(for engine: EngineConfig?) -> (value: String, subtitle: String?) {
        guard let engine else { return ("未选择", nil) }
        let provider = manager.provider(containingModel: engine.id)
        return ModelSummary.engineLine(
            name: engine.name,
            providerName: provider?.name,
            isBuiltIn: provider?.isBuiltIn ?? false
        )
    }

    private func usageRow<Content: View>(
        title: String,
        value: String,
        subtitle: String?,
        @ViewBuilder menu: () -> Content
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                Text(value)
                    .font(KOKType.control)
                    .foregroundStyle(value == "未选择" ? KOKColor.inkMuted : KOKColor.ink)
                if let subtitle {
                    Text(subtitle)
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.inkSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 12)

            Menu("更换") { menu() }
                .menuStyle(.borderlessButton)
                .tint(KOKAccent.strong)
                .fixedSize()
                .help("选择用于\(title)的模型")
                .accessibilityLabel("更换\(title)模型")
        }
        .padding(.horizontal, KOKSettings.rowPaddingH)
        .padding(.vertical, KOKSettings.rowPaddingV)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 大语言模型（服务商与凭据）

struct LLMProvidersCard: View {
    @ObservedObject private var manager = EngineManager.shared
    @State private var showingProviderManager = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BuiltinQuotaBanner { showingProviderManager = true }

            SettingsCard {
                SettingsRow("服务商与凭据", subtitle: "添加自己的 API Key、增删模型、测试连接") {
                    Button("管理…") { showingProviderManager = true }
                        .buttonStyle(KOKSubtleButtonStyle())
                        .accessibilityLabel("管理服务商与凭据")
                }
            }
            SettingsNote("KoK 内置服务开箱即用，不需要额外配置；只有想换用自己的服务时才需要进来。")
        }
        .sheet(isPresented: $showingProviderManager) {
            ProviderManagerView(onClose: { showingProviderManager = false })
                .frame(minWidth: 900, minHeight: 580)
        }
    }
}

// MARK: - 语言配置

/// 识别语言：只影响「系统（本机）」识别；云端识别会自己判断语种。
struct LanguageCard: View {
    @AppStorage("voice_locale") private var voiceLocale = VoiceLocale.chinese.rawValue

    var body: some View {
        SettingsCard {
            SettingsRow("识别语言", subtitle: "系统（本机）识别用；云端识别会自动判断语种") {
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

    private var usingCloudHyASR: Bool {
        backend == .builtinHyASR || backend == .tencentHyASR
    }

    private var usingCustomTencentCredentials: Bool { backend == .tencentHyASR }

    private var recognitionEngineSubtitle: String {
        switch backend {
        case .system: return VoiceInputService.preferredVoiceEngineDescription
        case .builtinHyASR: return "KoK 内置 · 实时流式"
        case .tencentHyASR: return "腾讯云 · 实时流式"
        }
    }

    private var tencentConfigured: Bool {
        !tencentAppID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !tencentSecretID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !tencentSecretKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsRow("识别引擎", subtitle: recognitionEngineSubtitle) {
                        Picker("", selection: $recognitionBackend) {
                            ForEach(VoiceRecognitionBackend.allCases) { item in
                                Text(item.title).tag(item.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                        .accessibilityLabel("识别引擎")
                    }

                }
            }

            if usingCustomTencentCredentials {
                SettingsCard {
                    VStack(spacing: 0) {
                        SettingsFieldRow("AppID") {
                            SettingsTextField(placeholder: "腾讯云账号 AppID", text: $tencentAppID)
                                .accessibilityLabel("腾讯云 AppID")
                        }
                        SettingsRowDivider()
                        SettingsFieldRow("SecretID") {
                            SettingsTextField(placeholder: "访问管理里的 SecretId", text: $tencentSecretID)
                                .accessibilityLabel("腾讯云 SecretID")
                        }
                        SettingsRowDivider()
                        SettingsFieldRow("SecretKey") {
                            SettingsTextField(placeholder: "访问管理里的 SecretKey", text: $tencentSecretKey, isSecure: true)
                                .accessibilityLabel("腾讯云 SecretKey")
                        }
                    }
                }
                SettingsNote("需要在腾讯云开通 Hy-ASR，并给当前子账号授予 QcloudASRFullAccess；按量计费。")
                if !tencentConfigured {
                    SettingsNote("还没有填完整的腾讯云凭证；开始语音输入时会失败并提示。")
                }
            } else if usingCloudHyASR {
                SettingsNote("免配置：音频直接发到腾讯云语音识别；中转只负责签名和每日限额。")
            }
            if usingCloudHyASR {
                SettingsNote("选云端识别后，录音会发送到腾讯云；不想上传时切回「系统（本机）」。")
            }
        }
        .onAppear { loadTencentCredentials() }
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
        SettingsToggleRow(
            "启用语音输入",
            subtitle: "关闭后不再响应语音输入快捷键；重新打开会恢复原来的键",
            isOn: binding
        )
    }
}

// MARK: - 语音输入行为

struct VoiceBehaviorCard: View {
    @AppStorage("voice_typing_fn_mode") private var voiceTypingFnMode = VoiceTypingController.FnMode.toggle.rawValue
    @AppStorage("voice_typing_polish") private var voiceTypingPolish = true
    @AppStorage("voice_typing_app_tone") private var voiceTypingAppTone = true
    @AppStorage("voice_typing_disable_thinking") private var disableThinking = true
    @AppStorage(VoicePolishLevel.defaultsKey) private var polishLevelRaw = VoicePolishLevel.standard.rawValue

    @ObservedObject private var engineManager = EngineManager.shared
    @ObservedObject private var voiceShortcuts = VoiceShortcutManager.shared

    private var voiceMode: VoiceTypingController.FnMode {
        VoiceTypingController.FnMode(rawValue: voiceTypingFnMode) ?? .toggle
    }

    private var voiceModeSubtitle: String {
        switch voiceMode {
        case .toggle: return "按一下开始，再按一下结束"
        case .hold: return "按住说话，松开后落入光标"
        }
    }

    var body: some View {
        SettingsCard {
            VStack(spacing: 0) {
                VoiceInputEnableRow()

                SettingsRowDivider()
                if voiceShortcuts.shortcut.isEnabled {
                    SettingsRow("触发方式", subtitle: voiceModeSubtitle) {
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
                } else {
                    SettingsRow("触发方式", subtitle: "先打开上面的开关") {
                        EmptyView()
                    }
                }

                SettingsRowDivider()
                SettingsToggleRow(
                    "语音输入后 AI 整理",
                    subtitle: "把口语整理成书面语；关闭则原样落字",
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
                        subtitle: "更快、更省；目前只对 DeepSeek 官方接口生效",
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
    @ObservedObject private var hotKeys = HotKeyManager.shared

    private var chatShortcutLabel: String {
        hotKeys.shortcut(for: .chat)?.displayString ?? "未设置"
    }

    var body: some View {
        SettingsCard {
            SettingsToggleRow(
                "识别后直接发送",
                subtitle: "松开就直接发出；关闭后先放进输入框确认（按住 \(chatShortcutLabel) 说话）",
                isOn: $voiceChatAutoSend
            )
        }
    }
}

// MARK: - 模型配置页

/// 模型配置：跟「用什么模型、怎么说话」有关的都在这里——
/// 大模型配置、语言配置、语音配置、语音输入、提示词。
/// 「现在用的是哪个模型」在「通用设置」页，避免同一件事两处都有。
struct ModelConfigPage: View {
    @ObservedObject private var manager = EngineManager.shared
    @ObservedObject private var voiceShortcuts = VoiceShortcutManager.shared

    var body: some View {
        SettingsPage("模型配置", subtitle: "大模型、语言、语音、语音输入与提示词") {
            SettingsSectionHeader("大模型配置", hint: "\(manager.providers.count) 个服务商")
            LLMProvidersCard()

            SettingsSectionHeader("语言配置", hint: "本机识别用")
            LanguageCard()

            SettingsSectionHeader(
                "语音配置",
                hint: VoiceRecognitionSettings.backend.sendsAudioToCloud ? "录音会上传" : "在本机完成"
            )
            VoiceModelCard()

            SettingsSectionHeader(
                "语音输入",
                hint: voiceShortcuts.shortcut.isEnabled ? "快捷键 \(voiceShortcuts.shortcut.displayString)" : "已停用"
            )
            VoiceBehaviorCard()

            SettingsSectionHeader("语音提问")
            VoiceChatCard()

            SettingsSectionHeader("提示词", hint: "通常不用改")
            PromptSettingsContent()
        }
        .onAppear {
            VoiceShortcutManager.shared.ensureRunning()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            VoiceShortcutManager.shared.ensureRunning()
        }
    }
}
