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
            SettingsSectionHeader("快捷键")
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
            SettingsRow(Self.title(action), subtitle: action == .chat ? "点按打开，按住提问" : nil) {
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
                Text("快捷键已被占用")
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

}

/// 语音输入那一行：副标题要跟着「点按 / 按住」变。
struct VoiceInputShortcutRow: View {
    var body: some View {
        let mode = VoiceTypingController.FnMode(rawValue: VoiceTypingController.storedModeRawValue) ?? .toggle
        return SettingsRow(
            "语音输入",
            subtitle: mode == .hold
                ? "按住说话，松开插入"
                : "点按开始，再按插入"
        ) {
            VoiceShortcutRecorder()
        }
    }
}

/// 始终显示三项权限，名称与 macOS 系统设置对应。
struct PermissionSettingsSection: View {
    @State private var voiceAuthorized = false
    @State private var screenRecordingAuthorized = false
    @State private var axTrusted = false
    @State private var screenRecordingNeedsRestart = false

    private var voicePermissionTitle: String {
        VoiceInputService.requiresSpeechPermission ? "麦克风与语音识别" : "麦克风"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsPermissionRow(title: voicePermissionTitle, granted: voiceAuthorized) {
                        Task {
                            await Permissions.grantVoice()
                            refresh()
                        }
                    }
                    SettingsRowDivider()
                    SettingsPermissionRow(title: "屏幕录制（截图）", granted: screenRecordingAuthorized,
                                          actionTitle: screenRecordingNeedsRestart ? "重启 KoK" : "授权") {
                        if screenRecordingNeedsRestart {
                            AppRelauncher.relaunch()
                        } else {
                            Permissions.grantScreenRecording()
                            screenRecordingNeedsRestart = true
                            refresh()
                        }
                    }
                    SettingsRowDivider()
                    SettingsPermissionRow(title: "辅助功能（取词与粘贴）", granted: axTrusted) {
                        Permissions.grantAccessibility()
                        refresh()
                    }
                }
            }
            SettingsNote("云端识别会将录音发送至腾讯云。开启语音整理后，转写文本会发送至整理服务。")
        }
        .padding(.top, KOKSettings.sectionHeaderTopPadding)
        .onAppear { refresh() }
        // 去系统设置勾完权限回来，状态要立刻变绿：不能只在 onAppear 刷一次
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refresh()
        }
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
            "登录时启动 KoK",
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
