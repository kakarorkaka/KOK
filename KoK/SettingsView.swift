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

/// 设置窗口的三个页签
enum SettingsTab: String, Hashable, CaseIterable {
    case general, engine, prompt
}

/// 设置窗口要落在哪个页签：引导卡、面板错误条里的「打开设置」都可能指定
final class SettingsRouter: ObservableObject {
    static let shared = SettingsRouter()
    @Published var tab: SettingsTab = .general
}

struct SettingsView: View {
    @ObservedObject private var router = SettingsRouter.shared
    @State private var selection: SettingsTab = .general
    
    var body: some View {
        TabView(selection: $selection) {
            // Tab 1: 通用
            GeneralSettingsTab()
                .tabItem { Label("通用", systemImage: "gear") }
                .tag(SettingsTab.general)
            
            // Tab 2: 引擎管理
            EngineSettingsTab()
                .tabItem { Label("引擎", systemImage: "server.rack") }
                .tag(SettingsTab.engine)
            
            // Tab 3: 提示词
            PromptSettingsTab()
                .tabItem { Label("提示词", systemImage: "text.bubble") }
                .tag(SettingsTab.prompt)
        }
        .frame(width: 720, height: 520)
        .onAppear { selection = router.tab }
        .onChange(of: router.tab) { _, newValue in selection = newValue }
        // 把用户的手动切换回写：否则窗口开着、用户手动切过页签之后，
        // 面板里的「去设置」就切不到目标页签了
        .onChange(of: selection) { _, newValue in router.tab = newValue }
    }
}

// MARK: - 分组表单的说明文字

/// 统一左对齐：默认的 footer 会被带到右侧那一列，看起来参差不齐
struct SettingsFooter: View {
    let text: String
    init(_ text: String) { self.text = text }
    
    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundColor(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Tab 1: 通用设置

struct GeneralSettingsTab: View {
    @AppStorage("voice_locale") private var voiceLocale = VoiceLocale.chinese.rawValue
    @AppStorage("voice_typing_fn_enabled") private var voiceTypingFnEnabled = true
    @AppStorage("voice_typing_polish") private var voiceTypingPolish = true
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
        Form {
            Section {
                ForEach(HotKeyAction.allCases) { action in
                    VStack(alignment: .leading, spacing: 2) {
                        LabeledContent(action.title) {
                            ShortcutRecorder(action: action)
                        }
                        if let hint = action.hint {
                            Text(hint)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            } header: {
                Text("快捷键")
            } footer: {
                SettingsFooter("翻译是主入口：选中文字按一下直接翻译；提问是合并键——点按打开、按住说话。语音输入则直接落字，不走面板。没反应时点「测试」。")
            }
            
            Section {
                Picker("识别语言", selection: $voiceLocale) {
                    ForEach(VoiceLocale.allCases) { locale in
                        Text(locale.title).tag(locale.rawValue)
                    }
                }
                
                permissionRow("麦克风与语音识别", granted: voiceAuthorized) {
                    Task {
                        await Permissions.grantVoice()
                        refreshPermissions()
                    }
                }
                
                permissionRow("屏幕录制（截图并复制用）", granted: screenRecordingAuthorized) {
                    Permissions.grantScreenRecording()
                    refreshPermissions()
                }
                
                permissionRow("辅助功能（读取选区、插入文字、Fn 监听、语音 Esc 取消）", granted: axTrusted) {
                    Permissions.grantAccessibility()
                    refreshPermissions()
                }
            } header: {
                Text("权限")
            } footer: {
                SettingsFooter("语音识别在本机完成，录音不出设备；开启「语音输入后 AI 整理」时，转写文字会发给当前对话引擎。授权后回到这里，状态会立刻更新。")
            }

            Section {
                Toggle("按住 Fn 键说话", isOn: $voiceTypingFnEnabled)
                    .onChange(of: voiceTypingFnEnabled) { _, newValue in
                        FunctionKeyMonitor.shared.setEnabled(newValue)
                    }

                Toggle("语音输入后 AI 整理", isOn: $voiceTypingPolish)
            } header: {
                Text("语音输入")
            } footer: {
                SettingsFooter("按住 Fn 或「语音输入」快捷键都能说话，关闭只停用 Fn。使用 Fn 时，系统「按下 Fn 键时」应设为「不执行任何操作」，否则可能同时弹出 emoji 或切换输入法。整理使用当前对话引擎，关闭则直接插入原始转写。")
            }
            
            Section {
                Toggle("开机自动启动", isOn: $launchAtLogin)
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
            
            Section {
                Toggle("退出后保留当前对话", isOn: $keepConversation)
                    .onChange(of: keepConversation) { _, newValue in
                        if !newValue {
                            ConversationStore.shared.delete()
                        }
                    }
            } header: {
                Text("对话记录")
            } footer: {
                SettingsFooter("默认关闭：对话只存在内存里。打开后存到本机，下次启动恢复；"
                     + "点「新对话」或关掉开关即删除（截图 / 参考图不会被保存）。")
            }
        }
        .formStyle(.grouped)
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
    
    
    /// 已授权显示绿勾；没授权显示橙色警告 + 「去授权」（按状态分流，见 Permissions）
    @ViewBuilder
    private func permissionRow(_ title: String, granted: Bool, request: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Label(title, systemImage: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundColor(granted ? .green : .orange)
            Spacer()
            if !granted {
                Button("去授权", action: request)
                    .controlSize(.small)
            }
        }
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
                Text(isRecording ? "请输入快捷键..." : keyString)
                    .frame(width: 140)
            }
            .buttonStyle(.bordered)
            .tint(isRecording ? .blue : .primary)
            .background(KeyMonitor(isRecording: $isRecording, action: action))
            
            if isRecording {
                Button("取消") { cancelRecording() }
                    .font(.caption)
            } else {
                Button("测试") { startTest() }
                    .font(.caption)
                    .disabled(testState == .waiting)
            }
            
            Group {
                switch testState {
                case .idle:
                    EmptyView()
                case .waiting:
                    Text("请按下快捷键…")
                        .foregroundColor(.secondary)
                case .passed:
                    Label("生效", systemImage: "checkmark.circle.fill")
                        .foregroundColor(.green)
                case .failed:
                    Label("未收到", systemImage: "xmark.circle.fill")
                        .foregroundColor(.red)
                        .help("这个组合可能被其它 App 占用了，换一个再试")
                }
            }
            .font(.caption)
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
