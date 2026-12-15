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

/// 设置窗口的四个页签
enum SettingsTab: String, Hashable, CaseIterable {
    case general, voice, engine, prompt

    var title: String {
        switch self {
        case .general: return "通用"
        case .voice: return "语音"
        case .engine: return "引擎"
        case .prompt: return "提示词"
        }
    }

    var iconName: String {
        switch self {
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
    @Published var tab: SettingsTab = .general
}

struct SettingsView: View {
    @ObservedObject private var router = SettingsRouter.shared
    @State private var selection: SettingsTab = SettingsRouter.shared.tab
    
    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(selection: $selection)

            Group {
                switch selection {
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 900, minHeight: 590)
        .background(KOKColor.windowFallback)
        .tint(KOKAccent.base)
        .onAppear { selection = router.tab }
        .onChange(of: router.tab) { _, newValue in selection = newValue }
        // 把用户的手动切换回写：否则窗口开着、用户手动切过页签之后，
        // 面板里的「去设置」就切不到目标页签了
        .onChange(of: selection) { _, newValue in router.tab = newValue }
    }
}

private struct SettingsSidebar: View {
    @Binding var selection: SettingsTab

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "5.10"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(selection: sidebarSelection) {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    Label(tab.title, systemImage: tab.iconName)
                        .tag(tab)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .padding(.top, 8)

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

// MARK: - 分组表单的说明文字

/// 统一左对齐：默认的 footer 会被带到右侧那一列，看起来参差不齐
struct SettingsFooter: View {
    let text: String
    init(_ text: String) { self.text = text }
    
    var body: some View {
        Text(text)
            .font(KOKType.caption)
            .foregroundStyle(KOKColor.inkSecondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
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
    
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                pageHeader

                sectionHeader("快捷键", trailing: "修改后立即生效")
                sectionCard {
                    ForEach(Array(HotKeyAction.allCases.enumerated()), id: \.element.id) { index, action in
                        if index > 0 {
                            rowDivider
                        }
                        shortcutRow(action)
                    }
                }

                sectionHeader("权限", trailing: "语音识别在本机完成")
                sectionCard {
                    permissionRow("麦克风与语音识别", granted: voiceAuthorized) {
                        Task {
                            await Permissions.grantVoice()
                            refreshPermissions()
                        }
                    }
                    rowDivider
                    permissionRow("屏幕录制（⌥C 截图）", granted: screenRecordingAuthorized) {
                        Permissions.grantScreenRecording()
                        refreshPermissions()
                    }
                    rowDivider
                    permissionRow("辅助功能（选区、插入、Esc）", granted: axTrusted) {
                        Permissions.grantAccessibility()
                        refreshPermissions()
                    }
                    .help("读取选区、插入文字、Fn 监听、语音 Esc 取消")
                }
                sectionNote("开启 AI 整理时，转写文字会发给当前对话引擎；授权后回到这里，状态会立刻更新。")

                sectionHeader("启动与记录", trailing: "全部只保存在本机")
                sectionCard {
                    toggleRow(
                        title: "开机自动启动",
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
                    rowDivider
                    toggleRow(
                        title: "退出后保留当前对话",
                        subtitle: "打开后存到本机，下次启动恢复",
                        isOn: $keepConversation
                    )
                    .onChange(of: keepConversation) { _, newValue in
                        if !newValue {
                            ConversationStore.shared.delete()
                        }
                    }
                }
                sectionNote("点「新对话」或关掉开关即删除；截图 / 参考图不会被保存。")
            }
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 22)
        }
        .background(KOKColor.windowFallback)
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

    private var pageHeader: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("通用")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(KOKColor.ink)
                Text("快捷键、权限与启动行为")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
            }
            Spacer(minLength: 12)
            HStack(spacing: 5) {
                Circle()
                    .fill(KOKColor.success)
                    .frame(width: 5, height: 5)
                Text("自动保存")
                    .font(KOKType.caption.weight(.semibold))
                    .foregroundStyle(KOKColor.success)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(KOKColor.success.opacity(0.08), in: Capsule())
            .padding(.top, 2)
        }
    }

    private func sectionHeader(_ title: String, trailing: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(KOKType.label.weight(.semibold))
                .foregroundStyle(KOKColor.inkSecondary)
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkMuted)
            }
        }
        .padding(.horizontal, 2)
        .padding(.top, 16)
        .padding(.bottom, 7)
    }

    private func sectionCard<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .background(
            KOKColor.surface,
            in: RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
                .stroke(KOKColor.hairline, lineWidth: 1)
        )
        .shadow(color: KOKColor.cardShadow, radius: 2, y: 1)
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(KOKColor.hairline)
            .frame(height: 1)
            .padding(.leading, 14)
    }

    private func sectionNote(_ text: String) -> some View {
        Text(text)
            .font(KOKType.caption)
            .foregroundStyle(KOKColor.inkMuted)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 2)
            .padding(.top, 7)
    }

    private func shortcutRow(_ action: HotKeyAction) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(shortcutTitle(action))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(KOKColor.ink)
                Text(shortcutHint(action))
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            ShortcutRecorder(action: action)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func shortcutTitle(_ action: HotKeyAction) -> String {
        switch action {
        case .translate: return "翻译选中内容"
        case .chat: return "提问 / 语音"
        case .voiceTyping: return "语音输入"
        case .screenshot: return "截图并复制"
        }
    }

    private func shortcutHint(_ action: HotKeyAction) -> String {
        switch action {
        case .translate: return "选中任意文字后按下快捷键"
        case .chat: return "点按打开面板，按住说话"
        case .voiceTyping: return "按住说话，整理后落入光标"
        case .screenshot: return "框选屏幕区域，直接复制到剪贴板"
        }
    }

    private func toggleRow(
        title: String,
        subtitle: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(KOKColor.ink)
                Text(subtitle)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .accessibilityLabel(title)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    /// 已授权显示绿勾；没授权显示橙色警告 + 「去授权」（按状态分流，见 Permissions）
    private func permissionRow(_ title: String, granted: Bool, request: @escaping () -> Void) -> some View {
        HStack(spacing: 9) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(granted ? KOKColor.success : KOKColor.warning)
                .frame(width: 20)

            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(KOKColor.ink)

            Spacer(minLength: 8)

            if granted {
                Text("已授权")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.success)
            } else {
                Button("去授权", action: request)
                    .buttonStyle(KOKSubtleButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 38)
    }
    
    private func refreshPermissions() {
        voiceAuthorized = Permissions.voiceGranted
        screenRecordingAuthorized = Permissions.screenRecordingGranted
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
                    .buttonStyle(IconButtonStyle())
                    .font(KOKType.caption)
                    .foregroundStyle(KOKAccent.strong)
                    .padding(.horizontal, 4)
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
