//
//  SettingsSharedSections.swift
//  KoK
//
//  设置首页里各分组共用的部件：快捷键、权限、开机自启、自动更新。
//  抽成独立部件是为了同一个分组只实现一次——不管它出现在哪一页都不会走偏。
//

import AppKit
import SwiftUI
import HotKey
import ServiceManagement
import ApplicationServices

extension View {
    /// 展示语音输入设置的页面共用：出现或回到前台时确保 Fn 监听在跑。
    func keepsVoiceInputShortcutRunning() -> some View {
        self
            .onAppear {
                VoiceShortcutManager.shared.ensureRunning()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                VoiceShortcutManager.shared.ensureRunning()
            }
    }
}

// MARK: - 共用部件

/// 通用页只显示三项基础操作。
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
                    VoiceInputShortcutRow(title: "语音输入与指令")
                    ForEach(HotKeyAction.primary) { action in
                        SettingsRowDivider()
                        row(action)
                    }
                }
            }
        }
        .onAppear { refreshAlternatives() }
        .onChange(of: hotKeys.conflictedActions) { _, _ in refreshAlternatives() }
    }

    private func row(_ action: HotKeyAction) -> some View {
        ShortcutActionRow(action: action, alternative: alternatives[action])
    }

    private func refreshAlternatives() {
        var result: [HotKeyAction: HotKeyManager.Shortcut] = [:]
        for action in HotKeyAction.primary where hotKeys.conflictedActions.contains(action) {
            if let alternative = hotKeys.suggestedAlternative(for: action) {
                result[action] = alternative
            }
        }
        alternatives = result
    }

    static func title(_ action: HotKeyAction) -> String {
        ShortcutActionRow.title(action)
    }

}

/// 单个快捷键动作行（含占用提示）。通用页与翻译任务页共用。
struct ShortcutActionRow: View {
    let action: HotKeyAction
    var alternative: HotKeyManager.Shortcut?
    var titleOverride: String? = nil
    @ObservedObject private var hotKeys = HotKeyManager.shared

    var body: some View {
        VStack(spacing: 0) {
            SettingsRow(titleOverride ?? Self.title(action), subtitle: action == .chat ? action.hint : nil) {
                ShortcutRecorder(action: action)
            }
            if hotKeys.conflictedActions.contains(action) {
                SettingsRowDivider()
                conflictRow
            }
        }
    }

    @ViewBuilder
    private var conflictRow: some View {
        SettingsRawRow(verticalPadding: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(KOKColor.warning)
                Text(hotKeys.unavailableShortcutMessage(for: action)
                    ?? (action == .screenshot ? "截图快捷键不可用，请重新录制" : "快捷键已被占用"))
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let alternative {
                    Button("换成 \(alternative.displayString)") {
                        hotKeys.applySuggestedAlternative(for: action)
                    }
                    .buttonStyle(KOKLinkButtonStyle())
                }
            }
        }
    }

    static func title(_ action: HotKeyAction) -> String {
        switch action {
        case .translate: return "划词翻译"
        case .chat: return "选中提问"
        case .screenshot: return "截图"
        case .speak: return "朗读选中内容"
        }
    }
}

/// 不属于基础操作。没有设置过的键不占位，录制后可随时关闭。
struct OptionalShortcutRow: View {
    let action: HotKeyAction
    @ObservedObject private var manager = HotKeyManager.shared

    var body: some View {
        let hasKey = manager.shortcut(for: action) != nil
        let enabled = !manager.disabledActions.contains(action)
        let title = action == .screenshot ? "截图工具快捷键" : "朗读选中文字"
        let hint = action == .screenshot
            ? "用于标注、复制或保存。提问框内可直接框选，无需设置此键。"
            : "使用系统语音朗读选区，再按一次停止。"
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                ActionLabel(title: title, subtitle: hint, icon: action == .screenshot ? "viewfinder" : "speaker.wave.2")
                    .help(hint)
                ShortcutRecorder(action: action)
                if hasKey {
                    Toggle("启用\(title)", isOn: Binding(
                        get: { enabled },
                        set: { manager.setEnabled($0, for: action) }
                    )).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }.padding(.horizontal, KOKSettings.rowPaddingH).frame(minHeight: 63)
            if manager.conflictedActions.contains(action) {
                SettingsRowDivider()
                SettingsRawRow {
                    Label(manager.unavailableShortcutMessage(for: action) ?? "快捷键已被占用，请重新录制。",
                          systemImage: "exclamationmark.triangle")
                        .font(KOKType.caption).foregroundStyle(KOKColor.warning)
                }
            }
        }
    }
}

/// 翻译任务页只展示翻译快捷键；录制器、占用探测与通用页完全相同。
struct TranslationShortcutSection: View {
    @ObservedObject private var hotKeys = HotKeyManager.shared
    @State private var alternative: HotKeyManager.Shortcut?

    var body: some View {
        ShortcutActionRow(action: .translate, alternative: alternative, titleOverride: "快捷键")
            .onAppear { refreshAlternative() }
            .onChange(of: hotKeys.conflictedActions) { _, _ in refreshAlternative() }
    }

    private func refreshAlternative() {
        alternative = hotKeys.conflictedActions.contains(.translate)
            ? hotKeys.suggestedAlternative(for: .translate)
            : nil
    }
}

/// 语音输入那一行：副标题跟着「点按 / 按住」变化。
struct VoiceInputShortcutRow: View {
    var title: String = "语音输入"
    @AppStorage("voice_typing_fn_mode") private var modeRaw = VoiceTypingController.FnMode.smart.rawValue

    @ObservedObject private var voice = VoiceShortcutManager.shared

    var body: some View {
        SettingsRow(
            title,
            subtitle: VoiceTypingController.FnMode.resolve(modeRaw, for: voice.shortcut).detail
        ) {
            VoiceShortcutRecorder()
        }
    }
}

// MARK: - 服务选择

/// 所有「更换服务」行共用的外观：状态、菜单内容由调用方提供。
struct ServiceSelectionRow<Content: View>: View {
    let title: String
    let value: String
    var subtitle: String?
    private let menu: () -> Content

    init(
        _ title: String,
        value: String,
        subtitle: String? = nil,
        @ViewBuilder menu: @escaping () -> Content
    ) {
        self.title = title
        self.value = value
        self.subtitle = subtitle
        self.menu = menu
    }

    var body: some View {
        let service = title.hasSuffix("服务") ? title : title + "服务"
        SettingsRow(title, subtitle: subtitle) {
            Menu { menu() } label: {
                Text(value).lineLimit(1).truncationMode(.middle).frame(maxWidth: 215, alignment: .trailing)
            }
                .menuStyle(.borderlessButton)
                .tint(KOKColor.ink)
                .lineLimit(1)
                .frame(maxWidth: 250, alignment: .trailing)
                .help("更换\(service)，当前为\(value)")
                .accessibilityLabel("更换\(service)，当前为\(value)")
        }
    }
}

/// 翻译服务选择；任务页与「AI 服务」页共用同一个 EngineManager。
struct TranslationServiceRow: View {
    var title = "翻译"
    @ObservedObject private var manager = EngineManager.shared

    var body: some View {
        ServiceSelectionRow(title, value: ModelSummary.serviceName(for: manager.selectedEngine, in: manager)) {
            EngineMenuContent(groups: manager.engineGroups(chatOnly: false), selectedId: manager.selectedEngine?.id) {
                manager.selectEngine(id: $0)
            }
        }
    }
}

/// 语音识别后端选择；凭据与语言细节由 `VoiceRecognitionConfiguration` 按需显示。
struct VoiceRecognitionSelectionRow: View {
    @AppStorage(VoiceRecognitionSettings.backendKey) private var recognitionBackend = VoiceRecognitionBackend.builtinHyASR.rawValue

    private var backend: VoiceRecognitionBackend {
        VoiceRecognitionBackend(rawValue: recognitionBackend) ?? .builtinHyASR
    }

    var body: some View {
        let summary = ModelSummary.voiceRecognitionSelection(backend)
        ServiceSelectionRow("语音识别", value: summary.value, subtitle: summary.subtitle) {
            ForEach(VoiceRecognitionBackend.allCases) { item in
                Button { recognitionBackend = item.rawValue } label: {
                    Text(item.title)
                    if item == backend { Image(systemName: "checkmark") }
                }
            }
        }
    }
}

/// 语音整理服务选择；「关闭」直接复用整理开关的持久化键。
struct VoiceCleanupServiceRow: View {
    @ObservedObject private var manager = EngineManager.shared
    @AppStorage("voice_typing_polish") private var polish = true

    var body: some View {
        ServiceSelectionRow(
            "语音整理",
            value: ModelSummary.voiceCleanupValue(
                polished: polish,
                followsChat: manager.voiceCleanupEngineId == nil,
                engineName: ModelSummary.serviceName(for: manager.voiceCleanupEngine, in: manager)
            )
        ) {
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

/// 始终显示三项权限，名称与 macOS 系统设置对应。
struct PermissionSettingsSection: View {
    @State private var voiceAuthorized = false
    @State private var screenRecordingAuthorized = false
    @State private var axTrusted = false
    @State private var didRequestScreenRecording = false
    @State private var checkingAccessibility = false

    private var voicePermissionTitle: String {
        VoiceInputService.requiresSpeechPermission ? "麦克风与语音识别" : "麦克风"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsPermissionRow(title: "辅助功能（取词与粘贴）", granted: axTrusted,
                                          actionTitle: "打开系统设置") {
                        Permissions.grantAccessibility()
                        checkingAccessibility = true
                        refresh()
                    }
                    SettingsRowDivider()
                    SettingsPermissionRow(title: voicePermissionTitle, granted: voiceAuthorized,
                                          actionTitle: Permissions.voiceSettingsRequired ? "打开系统设置" : "开启") {
                        Task {
                            await Permissions.grantVoice()
                            refresh()
                        }
                    }
                    SettingsRowDivider()
                    SettingsPermissionRow(title: "屏幕录制（截图）", granted: screenRecordingAuthorized,
                                          actionTitle: didRequestScreenRecording ? "打开系统设置" : "开启") {
                        if didRequestScreenRecording {
                            Permissions.open(.screenCapture)
                        } else {
                            Permissions.grantScreenRecording()
                            didRequestScreenRecording = true
                            refresh()
                        }
                    }
                }
            }
            if checkingAccessibility && !axTrusted {
                SettingsNote("在「辅助功能」列表中打开 KoK 的开关。返回这里时会重新检查。")
            }
            if didRequestScreenRecording && !screenRecordingAuthorized {
                SettingsNote("如果已在系统设置中开启屏幕录制，保存当前工作后退出并重新打开 KoK。")
            }
            SettingsNote("云端识别会将录音发送至腾讯云。开启语音整理后，转写文本会发送至整理服务。")
            HStack(spacing: 16) {
                Button("重新检查权限") { refresh() }
                Button("重新查看使用引导") { SettingsRouter.shared.showGuide?() }
            }
            .buttonStyle(KOKLinkButtonStyle())
            .padding(.leading, KOKSettings.rowPaddingH - KOKLinkButtonStyle.horizontalInset)
            .padding(.top, 12)
        }
        .padding(.top, KOKSettings.firstGroupInset)
        .onAppear { refresh() }
        .task(id: checkingAccessibility) {
            guard checkingAccessibility else { return }
            for _ in 0..<60 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if Permissions.accessibilityTrusted { refresh(); break }
            }
            checkingAccessibility = false
        }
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
        if screenRecordingAuthorized { didRequestScreenRecording = false }
        let trusted = Permissions.accessibilityTrusted
        if checkingAccessibility && trusted { VoiceShortcutManager.shared.ensureRunning() }
        axTrusted = trusted
        if axTrusted { checkingAccessibility = false }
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

    /// 服务选择行里的「语音识别」：当前用的是哪个后端、录音会不会出网。
    static func voiceRecognitionSelection(
        _ backend: VoiceRecognitionBackend
    ) -> (value: String, subtitle: String) {
        let value = backend == .system ? "系统识别" : voiceRecognitionName(backend)
        return (value, backend.sendsAudioToCloud ? "录音直传腾讯云" : "由 macOS 处理")
    }

    /// 服务选择行里的「语音整理」：关闭整理时就只说「关闭」。
    static func voiceCleanupValue(
        polished: Bool,
        followsChat: Bool,
        engineName: String
    ) -> String {
        guard polished else { return "关闭" }
        return followsChat ? "跟随提问" : engineName
    }

    /// 大语言模型那一行：内置服务只说「KoK 内置」；用户自己配的才显示模型名和服务商。
    static func engineLine(name: String, providerName: String?, isBuiltIn: Bool) -> (value: String, subtitle: String?) {
        if isBuiltIn { return ("KoK 内置", "默认配置，可更换") }
        return (name, providerName)
    }

    /// 服务选择菜单显示的当前值。内置服务只说服务商名；自配模型显示「服务商 · 模型」。
    static func serviceName(engineName: String, providerName: String?, isBuiltIn: Bool) -> String {
        guard let providerName else { return engineName }
        if isBuiltIn || providerName == engineName { return providerName }
        return "\(providerName) · \(engineName)"
    }

    /// 当前选中的引擎在同一份服务商数据里查显示名。
    static func serviceName(for engine: EngineConfig?, in manager: EngineManager) -> String {
        guard let engine else { return "未选择" }
        let provider = manager.provider(containingModel: engine.id)
        return serviceName(
            engineName: engine.name,
            providerName: provider?.name,
            isBuiltIn: provider?.isBuiltIn ?? false
        )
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
            return ("还没有可用的对话模型", "去「AI 服务」里添加一个就能开始用")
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
