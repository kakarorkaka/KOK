//
//  SimpleSettingsView.swift
//  KoK
//
//  设置的两层结构：
//  - 极简（默认）：一屏四张卡片——快捷键、现在用的模型、权限、偏好，再加一个默认折叠的「我的数据」。
//    普通用户只需要决定「按什么键」和「用的是哪个模型」，而默认已经是对的。
//  - 全部设置：打开侧栏底部的开关后，就是原来那五个入口，一个都不删。
//
//  极简页不另起一套组件：快捷键、权限、开机自启、自动更新都是从「通用」页抽出来的同一批部件，
//  两层只是可见范围不同——这样老用户不会迷路，新用户也不会被术语淹没。
//

import SwiftUI
import HotKey
import ServiceManagement
import ApplicationServices

// MARK: - 共用部件（极简页与通用页）

/// 快捷键分组：五个动作，点一下重录。
struct ShortcutSettingsSection: View {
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
    }

    private func row(_ action: HotKeyAction) -> some View {
        SettingsRow(Self.title(action), subtitle: Self.hint(action)) {
            ShortcutRecorder(action: action)
        }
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
            SettingsNote("录音在混元 ASR 下会发送到腾讯云；开启 AI 整理时，转写会发给当前对话服务。屏幕录制授权后需要重新打开 KoK。")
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
    static func voiceRecognitionName(_ backend: VoiceRecognitionBackend) -> String {
        switch backend {
        case .builtinHyASR: return "混元 ASR 3.0（内置，免配置）"
        case .tencentHyASR: return "混元 ASR 3.0（你的腾讯云账号）"
        case .system: return "系统本机识别（不上传）"
        }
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

/// 「现在用的模型」卡片：只读 + 「更换」，不给下拉框，避免误操作。
struct ModelSummaryCard: View {
    let onOpenFull: (SettingsTab) -> Void

    @ObservedObject private var manager = EngineManager.shared

    private var ai: (value: String, subtitle: String) {
        let chat = manager.selectedChatEngine
        return ModelSummary.aiLine(
            chat: chat,
            translate: manager.selectedEngine,
            cleanup: manager.voiceCleanupEngine,
            providerName: chat.flatMap { manager.provider(containingModel: $0.id)?.name }
        )
    }

    var body: some View {
        SettingsCard {
            VStack(spacing: 0) {
                SettingsRow("语音识别", subtitle: "说话转文字用的是它") {
                    HStack(spacing: 10) {
                        Text(ModelSummary.voiceRecognitionName(VoiceRecognitionSettings.backend))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(KOKColor.inkSecondary)
                        Button("更换") { onOpenFull(.advanced) }
                            .buttonStyle(KOKSubtleButtonStyle())
                            .accessibilityLabel("更换语音识别引擎")
                    }
                }
                SettingsRowDivider()
                SettingsRow("AI 模型", subtitle: ai.subtitle) {
                    HStack(spacing: 10) {
                        Text(ai.value)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(KOKColor.inkSecondary)
                        Button(manager.selectedChatEngine == nil ? "去添加" : "更换") { onOpenFull(.engine) }
                            .buttonStyle(KOKSubtleButtonStyle())
                            .accessibilityLabel("更换 AI 模型")
                    }
                }
            }
        }
    }
}

// MARK: - 偏好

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

/// 极简页的偏好：只放「会改变日常行为、而且改了不会出事」的几项。
struct SimplePreferencesCard: View {
    let onOpenFull: (SettingsTab) -> Void

    @AppStorage("voice_typing_fn_mode") private var voiceTypingFnMode = VoiceTypingController.FnMode.toggle.rawValue
    @AppStorage("voice_typing_polish") private var voiceTypingPolish = true
    @ObservedObject private var voiceShortcuts = VoiceShortcutManager.shared

    private var voiceMode: VoiceTypingController.FnMode {
        VoiceTypingController.FnMode(rawValue: voiceTypingFnMode) ?? .toggle
    }

    var body: some View {
        SettingsCard {
            VStack(spacing: 0) {
                VoiceInputEnableRow()

                SettingsRowDivider()
                if voiceShortcuts.shortcut.isEnabled {
                    SettingsRow("语音输入触发方式", subtitle: voiceMode == .hold ? "按住说话，松开结束" : "点按开始，再按一次结束") {
                        Picker("", selection: $voiceTypingFnMode) {
                            ForEach(VoiceTypingController.FnMode.allCases) { mode in
                                Text(mode.title).tag(mode.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 180)
                        .accessibilityLabel("语音输入触发方式")
                    }
                } else {
                    SettingsRow("语音输入触发方式", subtitle: "先打开上面的开关") {
                        EmptyView()
                    }
                }

                SettingsRowDivider()
                SettingsToggleRow(
                    "语音输入后 AI 整理",
                    subtitle: "把口语整理成书面语；关闭则原样落字",
                    isOn: $voiceTypingPolish
                )

                SettingsRowDivider()
                LaunchAtLoginRow()

                SettingsRowDivider()
                AutomaticUpdateRow()
            }
        }
    }
}

// MARK: - 我的数据（默认折叠）

struct MyDataCard: View {
    let onOpen: () -> Void

    @ObservedObject private var history = VoiceHistoryStore.shared
    @ObservedObject private var dictionary = VoiceDictionaryStore.shared
    @State private var expanded = false

    var body: some View {
        SettingsCard {
            VStack(spacing: 0) {
                Button {
                    withAnimation(KOKMotion.layout) { expanded.toggle() }
                } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("我的数据")
                                .font(KOKType.control)
                                .foregroundStyle(KOKColor.ink)
                            Text("语音记录 \(history.entries.count) 条 · 个人词典 \(dictionary.terms.count) 个词")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkSecondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(KOKColor.inkMuted)
                    }
                    .padding(.horizontal, KOKSettings.rowPaddingH)
                    .padding(.vertical, KOKSettings.rowPaddingV)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("我的数据，语音记录 \(history.entries.count) 条，个人词典 \(dictionary.terms.count) 个词")
                .accessibilityHint(expanded ? "收起" : "展开")

                if expanded {
                    SettingsRowDivider()
                    SettingsRawRow(verticalPadding: 8) {
                        HStack(spacing: 10) {
                            Button {
                                onOpen()
                            } label: {
                                Label("查看语音记录与词典", systemImage: "list.bullet")
                            }
                            .buttonStyle(KOKLinkButtonStyle())
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 极简设置页

struct SimpleSettingsView: View {
    let onOpenFull: (SettingsTab) -> Void

    var body: some View {
        SettingsPage("设置", subtitle: "常用的几项；更多选项在左下角「显示全部设置」里") {
            ShortcutSettingsSection()

            SettingsSectionHeader("现在用的模型", hint: "点「更换」可以换成自己的")
            ModelSummaryCard(onOpenFull: onOpenFull)

            PermissionSettingsSection()

            SettingsSectionHeader("偏好")
            SimplePreferencesCard(onOpenFull: onOpenFull)

            SettingsSectionHeader("我的数据", hint: "只保存在本机")
            MyDataCard(onOpen: { onOpenFull(.profile) })
        }
        .onAppear {
            VoiceShortcutManager.shared.ensureRunning()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            VoiceShortcutManager.shared.ensureRunning()
        }
    }
}
