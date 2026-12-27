//
//  SettingsSharedSections.swift
//  KoK
//
//  设置首页里各分组共用的部件：快捷键、权限、开机自启、自动更新。
//  抽成独立部件是为了同一个分组只实现一次——不管它出现在哪一页都不会走偏。
//

import SwiftUI
import HotKey
import ServiceManagement
import ApplicationServices

// MARK: - 共用部件

/// 快捷键分组：五个动作，点一下重录。
struct ShortcutSettingsSection: View {
    @ObservedObject private var hotKeys = HotKeyManager.shared
    /// 每个被占用的动作对应的可用替代组合。
    /// 探测系统要花时间，所以只在动作集合变化时重算，不放进视图的每次求值里。
    @State private var alternatives: [HotKeyAction: HotKeyManager.Shortcut] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("快捷键", hint: "修改后立即生效")
            SettingsCard {
                VStack(spacing: 0) {
                    row(.translate)
                    SettingsRowDivider()
                    row(.chat)
                    SettingsRowDivider()
                    VoiceInputShortcutRow()
                    SettingsRowDivider()
                    row(.screenshot)
                    SettingsRowDivider()
                    row(.speak)
                }
            }
        }
        .onAppear { refreshAlternatives() }
        .onChange(of: hotKeys.conflictedActions) { _, _ in refreshAlternatives() }
    }

    private func row(_ action: HotKeyAction) -> some View {
        VStack(spacing: 0) {
            SettingsRow(Self.title(action), subtitle: Self.hint(action)) {
                ShortcutRecorder(action: action)
            }
            if hotKeys.conflictedActions.contains(action) {
                SettingsRowDivider()
                conflictRow(action)
            }
        }
    }

    @ViewBuilder
    private func conflictRow(_ action: HotKeyAction) -> some View {
        SettingsRawRow(verticalPadding: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(KOKColor.warning)
                Text("这个组合已被别的 App 占用，按了不会有反应。")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let alternative = alternatives[action] {
                    Button("换成 \(alternative.displayString)") {
                        hotKeys.applySuggestedAlternative(for: action)
                    }
                    .buttonStyle(KOKLinkButtonStyle())
                }
            }
        }
    }

    private func refreshAlternatives() {
        var result: [HotKeyAction: HotKeyManager.Shortcut] = [:]
        for action in hotKeys.conflictedActions {
            if let alternative = hotKeys.suggestedAlternative(for: action) {
                result[action] = alternative
            }
        }
        alternatives = result
    }

    static func title(_ action: HotKeyAction) -> String {
        switch action {
        case .translate: return "翻译选中内容"
        case .chat: return "语音提问"
        case .screenshot: return "截图"
        case .speak: return "朗读选中内容"
        }
    }

    static func hint(_ action: HotKeyAction) -> String {
        switch action {
        case .translate: return "选中任意文字后按下快捷键"
        case .chat: return "点按打开面板，按住说话提问"
        case .screenshot: return "框选屏幕区域，标注后可复制或保存"
        case .speak: return "听选中单词 / 文字的发音，再按一次停止"
        }
    }
}

/// 语音输入那一行：副标题要跟着「点按 / 按住」变。
struct VoiceInputShortcutRow: View {
    var body: some View {
        let mode = VoiceTypingController.FnMode(rawValue: VoiceTypingController.storedModeRawValue) ?? .toggle
        return SettingsRow(
            "语音输入",
            subtitle: mode == .hold
                ? "按住说话，松开后直接落入当前光标"
                : "点按开始，再按一次结束；文字直接落入当前光标"
        ) {
            VoiceShortcutRecorder()
        }
    }
}

/// 权限分组：全部就绪时收成一行；缺哪项给哪项的入口。
struct PermissionSettingsSection: View {
    @ObservedObject private var hotKeys = HotKeyManager.shared

    @State private var voiceAuthorized = false
    @State private var screenRecordingAuthorized = false
    @State private var axTrusted = false
    @State private var screenRecordingNeedsRestart = false

    private var allGranted: Bool {
        voiceAuthorized && screenRecordingAuthorized && axTrusted
    }

    private var missingCount: Int {
        (!voiceAuthorized ? 1 : 0) + (!screenRecordingAuthorized ? 1 : 0) + (!axTrusted ? 1 : 0)
    }

    private var voicePermissionTitle: String {
        VoiceInputService.requiresSpeechPermission ? "麦克风与语音识别" : "麦克风"
    }

    private var screenshotPermissionTitle: String {
        guard let shortcut = hotKeys.shortcut(for: .screenshot)?.displayString else { return "截图" }
        return "截图（\(shortcut)）"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("权限", hint: allGranted ? "已就绪" : "还差 \(missingCount) 项")
            SettingsCard {
                VStack(spacing: 0) {
                    if allGranted {
                        summaryRow
                    } else {
                        if !voiceAuthorized {
                            SettingsPermissionRow(title: voicePermissionTitle, granted: false) {
                                Task {
                                    await Permissions.grantVoice()
                                    refresh()
                                }
                            }
                        }
                        if !voiceAuthorized && (!screenRecordingAuthorized || !axTrusted) {
                            SettingsRowDivider()
                        }
                        if !screenRecordingAuthorized {
                            SettingsPermissionRow(
                                title: screenshotPermissionTitle,
                                granted: false,
                                actionTitle: screenRecordingNeedsRestart ? "重新打开" : "去授权",
                                action: {
                                    if screenRecordingNeedsRestart {
                                        AppRelauncher.relaunch()
                                    } else {
                                        Permissions.grantScreenRecording()
                                        screenRecordingNeedsRestart = true
                                        refresh()
                                    }
                                }
                            )
                        }
                        if !screenRecordingAuthorized && !axTrusted {
                            SettingsRowDivider()
                        }
                        if !axTrusted {
                            SettingsPermissionRow(title: "读选区和自动填入", granted: false) {
                                Permissions.grantAccessibility()
                                refresh()
                            }
                        }
                    }
                }
            }
            SettingsNote("用云端语音识别时，录音会发送到腾讯云；开启 AI 整理时，转写会发给当前对话服务。屏幕录制授权后需要重新打开 KoK。")
        }
        .onAppear { refresh() }
        // 去系统设置勾完权限回来，状态要立刻变绿：不能只在 onAppear 刷一次
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refresh()
        }
    }

    private var summaryRow: some View {
        HStack(spacing: 9) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(KOKColor.success)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text("权限已就绪")
                    .font(KOKType.control)
                    .foregroundStyle(KOKColor.ink)
                Text("语音、截图和文字读写都已授权")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, KOKSettings.rowPaddingH)
        .padding(.vertical, KOKSettings.rowPaddingV)
        .frame(minHeight: 42)
    }

    private func refresh() {
        voiceAuthorized = Permissions.voicePermissionSatisfied
        screenRecordingAuthorized = Permissions.screenRecordingGranted
        if screenRecordingAuthorized { screenRecordingNeedsRestart = false }
        axTrusted = Permissions.accessibilityTrusted
    }
}

/// 开机自启动：状态在系统里，读写都要走 SMAppService。
struct LaunchAtLoginRow: View {
    @State private var launchAtLogin: Bool = {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }()

    var body: some View {
        SettingsToggleRow(
            "开机自动启动",
            subtitle: "登录后自动启动 KoK",
            isOn: $launchAtLogin
        )
        .onChange(of: launchAtLogin) { _, newValue in
            if #available(macOS 13.0, *) {
                do {
                    if newValue {
                        try SMAppService.mainApp.register()
                    } else {
                        try SMAppService.mainApp.unregister()
                    }
                } catch {
                    print("开机自启动设置失败: \(error)")
                    launchAtLogin = !newValue
                }
            }
        }
    }
}

/// 自动检查更新：用 @AppStorage 做镜像，保证开关自己会刷新；写入仍走 UpdaterBridge（它要通知 Sparkle）。
struct AutomaticUpdateRow: View {
    @AppStorage(UpdaterBridge.automaticChecksKey) private var mirror = true

    private var binding: Binding<Bool> {
        Binding(
            get: { mirror },
            set: { newValue in
                mirror = newValue
                UpdaterBridge.automaticChecksEnabled = newValue
            }
        )
    }

    var body: some View {
        SettingsToggleRow(
            "自动检查更新",
            subtitle: "每天检查一次；有新版本时在状态栏提示",
            isOn: binding
        )
    }
}

// MARK: - 现在用的模型

/// 把「当前用的是什么」翻译成人话。纯函数，方便单测。
enum ModelSummary {
    /// 内置服务不暴露上游模型名：用户只需要知道「这是 KoK 内置的默认配置」。
    static func voiceRecognitionName(_ backend: VoiceRecognitionBackend) -> String {
        switch backend {
        case .builtinHyASR: return "KoK 内置"
        case .tencentHyASR: return "腾讯云语音识别（你的账号）"
        case .system: return "系统本机识别（不上传）"
        }
    }

    /// 大语言模型那一行：内置服务只说「KoK 内置」；用户自己配的才显示模型名和服务商。
    static func engineLine(name: String, providerName: String?, isBuiltIn: Bool) -> (value: String, subtitle: String?) {
        if isBuiltIn { return ("KoK 内置", "默认配置，可更换") }
        return (name, providerName)
    }

    /// 三个用途都用同一个模型时只报一个名字；否则逐个说清楚。
    /// `providerName` 用来说明这个模型来自哪个服务商（内置 / 你自己的）。
    static func aiLine(
        chat: EngineConfig?,
        translate: EngineConfig?,
        cleanup: EngineConfig?,
        providerName: String? = nil
    ) -> (value: String, subtitle: String) {
        guard let chat else {
            return ("还没有可用的对话模型", "去「服务」里添加一个就能开始用")
        }
        let source = providerName.map { "\($0) · " } ?? ""
        let ids = [chat.id, translate?.id, cleanup?.id].compactMap { $0 }
        if Set(ids).count == 1 {
            return (chat.name, "\(source)对话、翻译、语音整理都用它")
        }
        var parts = ["对话：\(chat.name)"]
        if let translate, translate.id != chat.id { parts.append("翻译：\(translate.name)") }
        if let cleanup, cleanup.id != chat.id { parts.append("语音整理：\(cleanup.name)") }
        return (chat.name, "\(source)\(parts.joined(separator: " · "))")
    }
}
