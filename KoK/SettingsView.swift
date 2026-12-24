//
//  SettingsView.swift
//  KoK
//
//  Created by Kakar on 2025/12/4.
//

import SwiftUI
import Combine
import HotKey
import Carbon
import ServiceManagement
import ApplicationServices

/// 设置窗口的页签：概览 + 四个设置子页
enum SettingsTab: String, Hashable, CaseIterable {
    case overview, general, voice, engine, prompt

    var title: String {
        switch self {
        case .overview: return "概览"
        case .general: return "通用"
        case .voice: return "语音"
        case .engine: return "引擎"
        case .prompt: return "提示词"
        }
    }

    var iconName: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .general: return "slider.horizontal.3"
        case .voice: return "waveform"
        case .engine: return "server.rack"
        case .prompt: return "text.bubble"
        }
    }
}

/// 设置窗口要落在哪个页签：引导卡、面板错误条里的「打开设置」都可能指定
final class SettingsRouter: ObservableObject {
    static let shared = SettingsRouter()
    @Published var tab: SettingsTab = .overview
}

struct SettingsView: View {
    @ObservedObject private var router = SettingsRouter.shared
    @State private var selection: SettingsTab = SettingsRouter.shared.tab
    
    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(selection: $selection)

            ZStack {
                Group {
                    switch selection {
                    case .overview:
                        OverviewSettingsTab()
                    case .general:
                        GeneralSettingsTab()
                    case .voice:
                        VoiceSettingsTab()
                    case .engine:
                        EngineSettingsTab()
                    case .prompt:
                        PromptSettingsTab()
                    }
                }
                .transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .kokAnimation(KOKMotion.surface, value: selection)
        }
        .frame(minWidth: KOKSettingsWindow.minWidth, minHeight: KOKSettingsWindow.minHeight)
        .background(KOKColor.windowFallback)
        .tint(KOKAccent.base)
        .onAppear {
            if selection != router.tab { selection = router.tab }
        }
        .onChange(of: router.tab) { _, newValue in
            if selection != newValue { selection = newValue }
        }
        // 把用户的手动切换回写：否则窗口开着、用户手动切过页签之后，
        // 面板里的「去设置」就切不到目标页签了
        .onChange(of: selection) { _, newValue in
            // 避免与上面的反向同步互相赋值：同一个值不重复写。
            if router.tab != newValue { router.tab = newValue }
        }
    }
}

private struct SettingsSidebar: View {
    @Binding var selection: SettingsTab

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "5.10"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                KOKBrandMark(size: 30)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("KoK")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(KOKColor.ink)
                    Text("翻译与语音输入")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(KOKColor.inkSecondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 6)

            List(selection: sidebarSelection) {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    Label(tab.title, systemImage: tab.iconName)
                        .tag(tab)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .padding(.top, 2)

            Spacer(minLength: 12)

            Text("v\(version)")
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(KOKColor.inkMuted)
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
        }
        .frame(width: 184, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(KOKColor.sidebarBackground)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(KOKColor.hairline)
                .frame(width: 1)
        }
    }

    private var sidebarSelection: Binding<SettingsTab?> {
        Binding(
            get: { selection },
            set: { newValue in
                if let newValue { selection = newValue }
            }
        )
    }
}

// MARK: - Tab 1: 通用设置

struct GeneralSettingsTab: View {
    @AppStorage("keep_conversation") private var keepConversation = false
    
    @State private var launchAtLogin: Bool = {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }()
    
    @State private var voiceAuthorized = false
    @State private var screenRecordingAuthorized = false
    @State private var axTrusted = false
    @State private var screenRecordingNeedsRestart = false
    @State private var confirmingDisableKeepConversation = false

    private var voicePermissionTitle: String {
        VoiceInputService.requiresSpeechPermission ? "麦克风与语音识别" : "麦克风"
    }
    
    var body: some View {
        SettingsPage("通用", subtitle: "快捷键、权限与启动行为") {
            SettingsSectionHeader("快捷键", hint: "修改后立即生效")
            SettingsCard {
                VStack(spacing: 0) {
                    ForEach(Array(HotKeyAction.allCases.enumerated()), id: \.element.id) { index, action in
                        if index > 0 {
                            SettingsRowDivider()
                        }
                        shortcutRow(action)
                    }
                }
            }

            SettingsSectionHeader("权限", hint: "按识别引擎需要")
            SettingsCard {
                VStack(spacing: 0) {
                    permissionRow(voicePermissionTitle, granted: voiceAuthorized) {
                        Task {
                            await Permissions.grantVoice()
                            refreshPermissions()
                        }
                    }
                    SettingsRowDivider()
                    SettingsPermissionRow(
                        title: "屏幕录制（⌥C 截图）",
                        granted: screenRecordingAuthorized,
                        actionTitle: screenRecordingNeedsRestart ? "重新打开" : "去授权",
                        action: {
                            if screenRecordingNeedsRestart {
                                AppRelauncher.relaunch()
                            } else {
                                Permissions.grantScreenRecording()
                                screenRecordingNeedsRestart = true
                                refreshPermissions()
                            }
                        }
                    )
                    SettingsRowDivider()
                    permissionRow("辅助功能（选区、插入、Esc）", granted: axTrusted) {
                        Permissions.grantAccessibility()
                        refreshPermissions()
                    }
                    .help("读取选区、插入文字、Fn 监听、语音 Esc 取消")
                }
            }
            SettingsNote("选择混元 ASR 时，录音会发送到腾讯云。开启 AI 整理时，转写文字会发给当前对话引擎。语音与辅助功能授权后回到这里会自动更新；屏幕录制开启后需重新打开 KoK 才生效。")

            SettingsSectionHeader("启动与记录", hint: "全部只保存在本机")
            SettingsCard {
                VStack(spacing: 0) {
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
                    SettingsRowDivider()
                    SettingsToggleRow(
                        "退出后保留当前对话",
                        subtitle: "打开后存到本机，下次启动恢复",
                        isOn: Binding(
                            get: { keepConversation },
                            set: { newValue in
                                guard !newValue else {
                                    keepConversation = true
                                    return
                                }
                                if FileManager.default.fileExists(atPath: ConversationStore.shared.storedURL.path) {
                                    confirmingDisableKeepConversation = true
                                } else {
                                    keepConversation = false
                                    ConversationStore.shared.delete()
                                }
                            }
                        )
                    )
                    .alert(
                        "关闭并删除已保存的对话？",
                        isPresented: $confirmingDisableKeepConversation
                    ) {
                        Button("关闭并删除", role: .destructive) {
                            keepConversation = false
                            ConversationStore.shared.delete()
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("关闭后不再保存或恢复对话；本机已经保存的这一段会一起删除。")
                    }
                }
            }
            SettingsNote("点「新对话」或关掉开关即删除；截图 / 参考图不会被保存。")
        }
        .onAppear {
            refreshPermissions()
            FunctionKeyMonitor.shared.ensureRunningIfEnabled()
        }
        // 去系统设置勾完权限回来，状态要立刻变绿：不能只在 onAppear 刷一次
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
            FunctionKeyMonitor.shared.ensureRunningIfEnabled()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refreshPermissions()
        }
    }

    // MARK: - 通用页布局

    private func shortcutRow(_ action: HotKeyAction) -> some View {
        SettingsRow(shortcutTitle(action), subtitle: shortcutHint(action)) {
            ShortcutRecorder(action: action)
        }
    }

    private func shortcutTitle(_ action: HotKeyAction) -> String {
        switch action {
        case .translate: return "翻译选中内容"
        case .chat: return "提问 / 语音"
        case .screenshot: return "截图"
        case .speak: return "朗读选中内容"
        }
    }

    private func shortcutHint(_ action: HotKeyAction) -> String {
        switch action {
        case .translate: return "选中任意文字后按下快捷键"
        case .chat: return "点按打开面板，按住说话"
        case .screenshot: return "框选屏幕区域，标注后可复制或保存"
        case .speak: return "听选中单词 / 文字的发音，再按一次停止"
        }
    }

    /// 已授权显示绿勾；没授权显示橙色警告 + 「去授权」（按状态分流，见 Permissions）
    private func permissionRow(_ title: String, granted: Bool, request: @escaping () -> Void) -> some View {
        SettingsPermissionRow(title: title, granted: granted, action: request)
    }
    
    private func refreshPermissions() {
        voiceAuthorized = Permissions.voicePermissionSatisfied
        screenRecordingAuthorized = Permissions.screenRecordingGranted
        if screenRecordingAuthorized { screenRecordingNeedsRestart = false }
        axTrusted = Permissions.accessibilityTrusted
    }
}

// MARK: - 快捷键录制器

struct ShortcutRecorder: View {
    var action: HotKeyAction = .translate
    
    @ObservedObject var manager = HotKeyManager.shared
    @State private var isRecording = false
    @State private var testState: TestState = .idle
    
    private enum TestState: Equatable {
        case idle
        case waiting
        case passed
        case failed
    }
    
    var keyString: String {
        guard let shortcut = manager.shortcut(for: action) else {
            return "未设置"
        }
        return shortcut.displayString
    }
    
    var body: some View {
        HStack(spacing: 8) {
            Button(action: {
                startRecording()
            }) {
                if isRecording {
                    Text("请输入快捷键…")
                        .font(KOKType.caption)
                        .foregroundStyle(KOKAccent.strong)
                } else {
                    KOKShortcutKeys(shortcut: keyString)
                }
            }
            .buttonStyle(KOKSubtleButtonStyle())
            .background(KeyMonitor(isRecording: $isRecording, action: action))
            .help("点击重新录制")
            .accessibilityLabel(isRecording ? "请输入新的快捷键" : "当前快捷键 \(keyString)，点击重新录制")
            
            if isRecording {
                Button("取消") { cancelRecording() }
                    .buttonStyle(KOKSubtleButtonStyle())
            } else {
                Button("测试") { startTest() }
                    .buttonStyle(KOKSubtleButtonStyle())
                    .disabled(testState == .waiting)
                    .opacity(testState == .waiting ? 0.55 : 1)
            }
            
            Group {
                switch testState {
                case .idle:
                    EmptyView()
                case .waiting:
                    Text("请按下快捷键…")
                        .foregroundStyle(KOKColor.inkSecondary)
                case .passed:
                    Label("生效", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(KOKColor.success)
                case .failed:
                    Label("未收到", systemImage: "xmark.circle.fill")
                        .foregroundStyle(KOKColor.danger)
                        .help("这个组合可能被其它 App 占用了，换一个再试")
                }
            }
            .font(KOKType.caption)
            .fixedSize()
        }
        .onChange(of: isRecording) { _, recording in
            // 提交 / Esc / 取消 / 超时都把 isRecording 置成 false，统一在这里收尾
            if !recording { finishRecording() }
        }
        .onChange(of: manager.recordingAction) { _, current in
            // 别的录制器接管了：自己必须退出录制态，否则监视器还装着，
            // 按一个组合会被两个监视器各注册一次
            if isRecording && current != action { isRecording = false }
        }
        .onDisappear {
            // 视图消失时还在录：必须收尾，否则三个全局快捷键会一直注销着
            if isRecording { cancelRecording() }
        }
    }
    
    /// macOS 不提供「快捷键是否被别的 App 占用」的查询接口，
    /// 注册冲突时也不会报错，所以只能让用户按一次来实测。
    private func startTest() {
        testState = .waiting
        
        HotKeyManager.shared.testObserver = { triggered in
            guard triggered == action else { return }
            HotKeyManager.shared.testObserver = nil
            testState = .passed
        }
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            if HotKeyManager.shared.testObserver != nil {
                HotKeyManager.shared.testObserver = nil
                testState = .failed
            }
        }
    }
    
    func startRecording() {
        guard !isRecording else { return }
        testState = .idle
        isRecording = true
        // 超时放弃的计时放在 HotKeyManager 里（单元测试能覆盖这条链），
        // 到点时由它回调这里退出录制态。
        manager.beginRecording(action) { isRecording = false }
    }
    
    /// 退出录制并恢复原键：Esc、取消按钮、视图消失都走这里。
    private func cancelRecording() {
        isRecording = false
        finishRecording()
    }
    
    /// 收尾：只结束自己的录制，别误伤已经接管过去的别的录制器。
    private func finishRecording() {
        manager.endRecording(action)
    }
}

// MARK: - 键盘事件监听器

struct KeyMonitor: NSViewRepresentable {
    @Binding var isRecording: Bool
    var action: HotKeyAction = .translate
    
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            view.window?.makeFirstResponder(view)
        }
        return view
    }
    
    func updateNSView(_ nsView: NSView, context: Context) {
        if isRecording {
            nsView.window?.makeFirstResponder(nsView)
            
            if let oldMonitor = context.coordinator.monitor {
                NSEvent.removeMonitor(oldMonitor)
                context.coordinator.monitor = nil
            }
            
            context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                // Esc：退出录制并恢复原键（原先没有取消路径，点了就只能录一个组合）
                if event.keyCode == 53 {
                    DispatchQueue.main.async {
                        self.isRecording = false
                    }
                    return nil
                }
                
                if event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
                    return event
                }
                
                let keyCode = event.keyCode
                let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                
                if let key = Key(carbonKeyCode: UInt32(keyCode)) {
                    HotKeyManager.shared.register(action, key: key, modifiers: modifiers)
                }
                
                DispatchQueue.main.async {
                    self.isRecording = false
                }
                
                return nil
            }
        } else {
            if let monitor = context.coordinator.monitor {
                NSEvent.removeMonitor(monitor)
                context.coordinator.monitor = nil
            }
        }
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }
    
    class Coordinator {
        var monitor: Any?
    }
}
