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

/// 设置窗口只把每天会改的东西放在前面；其余全部收进「高级」。
enum SettingsTab: String, Hashable, CaseIterable {
    case general, voice, engine, profile, advanced

    var title: String {
        switch self {
        case .general: return "通用"
        case .voice: return "语音"
        case .engine: return "服务"
        case .profile: return "个人"
        case .advanced: return "高级"
        }
    }

    var iconName: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .voice: return "waveform"
        case .engine: return "server.rack"
        case .profile: return "person.crop.circle"
        case .advanced: return "ellipsis.circle"
        }
    }
}

/// 设置窗口要落在哪个页签：引导卡、面板错误条里的「打开设置」都可能指定
final class SettingsRouter: ObservableObject {
    static let shared = SettingsRouter()
    @Published var tab: SettingsTab = .general
    /// 「高级」里的分段选择。
    @Published var advancedSection: AdvancedSettingsSection = .voice
}

struct SettingsView: View {
    @ObservedObject private var router = SettingsRouter.shared
    @State private var selection: SettingsTab = SettingsRouter.shared.tab

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(selection: $selection)

            ZStack {
                LinearGradient(
                    colors: [KOKColor.paperTop, KOKColor.paperBottom],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                Group {
                    switch selection {
                    case .general:
                        GeneralSettingsTab()
                    case .voice:
                        VoiceSettingsTab()
                    case .engine:
                        EngineSettingsTab()
                    case .profile:
                        PersonalSettingsTab()
                    case .advanced:
                        AdvancedSettingsTab()
                    }
                }
                .transition(.opacity)
                .padding(.top, KOKSettingsWindow.chromeTopInset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .kokAnimation(KOKMotion.surface, value: selection)
        }
        .frame(minWidth: KOKSettingsWindow.minWidth, minHeight: KOKSettingsWindow.minHeight)
        .background(Color.clear)
        .ignoresSafeArea()
        .tint(KOKAccent.base)
        .onAppear {
            if selection != router.tab { selection = router.tab }
        }
        .onChange(of: router.tab) { _, newValue in
            if selection != newValue { selection = newValue }
        }
        // 把用户的手动切换回写：否则窗口开着、用户手动切过页签之后，
        // 面板里的「去设置」就切不到目标页签了
        .onChange(of: selection) { oldValue, newValue in
            // 避免与上面的反向同步互相赋值：同一个值不重复写。
            if router.tab != newValue { router.tab = newValue }
            if oldValue != newValue { KOKAccessibility.announce(newValue.title) }
        }
    }
}

private struct SettingsSidebar: View {
    @Binding var selection: SettingsTab
    @FocusState private var focusedTab: SettingsTab?

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "5.10"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("KoK")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(KOKColor.chromeText)
                Text("翻译与语音输入")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(KOKColor.chromeTextSecondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, KOKSettingsWindow.chromeTopInset + 22)

            VStack(spacing: 4) {
                ForEach(SettingsTab.allCases.filter { $0 != .advanced }, id: \.self) { tab in
                    SettingsSidebarItem(
                        tab: tab,
                        selection: $selection,
                        focusedTab: $focusedTab
                    )
                }

                Rectangle()
                    .fill(KOKColor.chromeHairline)
                    .frame(height: 1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)

                SettingsSidebarItem(
                    tab: .advanced,
                    selection: $selection,
                    focusedTab: $focusedTab
                )
            }
            .padding(.horizontal, 12)
            .padding(.top, 28)

            Spacer(minLength: 12)

            Text("v\(version)")
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(KOKColor.chromeTextMuted)
                .padding(.horizontal, 22)
                .padding(.bottom, 16)
        }
        .frame(width: KOKSettings.sidebarWidth, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(KOKChromeGlassBackground(cornerRadius: 0))
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(KOKColor.chromeHairline)
                .frame(width: 1)
        }
    }
}

private struct SettingsSidebarItem: View {
    let tab: SettingsTab
    @Binding var selection: SettingsTab
    @FocusState.Binding var focusedTab: SettingsTab?

    @State private var hovering = false

    private var isSelected: Bool { selection == tab }
    private var isFocused: Bool { focusedTab == tab }

    var body: some View {
        Button { selection = tab } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.iconName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(width: 18, alignment: .center)
                    .opacity(isSelected ? 0.96 : 0.70)

                Text(tab.title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? KOKColor.chromeText : KOKColor.chromeTextSecondary)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        isSelected
                            ? AnyShapeStyle(LinearGradient(
                                colors: [Color.white.opacity(0.20), Color.white.opacity(0.09)],
                                startPoint: .top,
                                endPoint: .bottom
                            ))
                            : AnyShapeStyle(hovering ? Color.white.opacity(0.065) : Color.clear)
                    )
            }
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.white.opacity(0.20), lineWidth: 1)
                }
            }
            .overlay {
                if isFocused {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.white.opacity(0.72), lineWidth: 2)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .focused($focusedTab, equals: tab)
        .onKeyPress(.upArrow) { moveSelection(by: -1); return .handled }
        .onKeyPress(.downArrow) { moveSelection(by: 1); return .handled }
        .foregroundStyle(isSelected ? KOKColor.chromeText : KOKColor.chromeTextSecondary)
        .onHover { hovering = $0 }
        .kokAnimation(KOKMotion.feedback, value: hovering)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// 原生 List 的上下键选择是键盘用户的主要路径；换成自定义按钮后把它补回来。
    private func moveSelection(by offset: Int) {
        let tabs = SettingsTab.allCases
        guard let current = tabs.firstIndex(of: tab) else { return }
        let nextIndex = current + offset
        guard tabs.indices.contains(nextIndex) else { return }
        let next = tabs[nextIndex]
        selection = next
        focusedTab = next
    }
}

// MARK: - Tab 1: 通用设置

struct GeneralSettingsTab: View {
    @ObservedObject private var hotKeys = HotKeyManager.shared
    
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

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    private var automaticUpdateBinding: Binding<Bool> {
        Binding(
            get: { UpdaterBridge.automaticChecksEnabled },
            set: { UpdaterBridge.automaticChecksEnabled = $0 }
        )
    }

    private var voicePermissionTitle: String {
        VoiceInputService.requiresSpeechPermission ? "麦克风与语音识别" : "麦克风"
    }
    
    var body: some View {
        SettingsPage("通用", subtitle: "快捷键、权限与启动行为") {
            SettingsSectionHeader("快捷键", hint: "修改后立即生效")
            SettingsCard {
                VStack(spacing: 0) {
                    shortcutRow(.translate)
                    SettingsRowDivider()
                    shortcutRow(.chat)
                    SettingsRowDivider()
                    voiceShortcutRow
                    SettingsRowDivider()
                    shortcutRow(.screenshot)
                    SettingsRowDivider()
                    shortcutRow(.speak)
                }
            }

            SettingsSectionHeader("权限", hint: allPermissionsGranted ? "已就绪" : "还差 \(missingPermissionCount) 项")
            SettingsCard {
                VStack(spacing: 0) {
                    if allPermissionsGranted {
                        permissionSummaryRow
                    } else {
                        if !voiceAuthorized {
                            permissionRow(voicePermissionTitle, granted: false) {
                                Task {
                                    await Permissions.grantVoice()
                                    refreshPermissions()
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
                                        refreshPermissions()
                                    }
                                }
                            )
                        }
                        if !screenRecordingAuthorized && !axTrusted {
                            SettingsRowDivider()
                        }
                        if !axTrusted {
                            permissionRow("读选区和自动填入", granted: false) {
                                Permissions.grantAccessibility()
                                refreshPermissions()
                            }
                        }
                    }
                }
            }
            SettingsNote("录音在混元 ASR 下会发送到腾讯云；开启 AI 整理时，转写会发给当前对话服务。屏幕录制授权后需要重新打开 KoK。")

            HealthCenterSection()

            SettingsSectionHeader("更新", hint: "自动检查已\(UpdaterBridge.automaticChecksEnabled ? "开启" : "关闭")")
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsToggleRow(
                        "自动检查更新",
                        subtitle: "每天检查一次；有新版本时在状态栏提示",
                        isOn: automaticUpdateBinding
                    )
                    SettingsRowDivider()
                    SettingsRawRow(verticalPadding: 8) {
                        HStack(spacing: 10) {
                            Button {
                                UpdaterBridge.requestCheck()
                            } label: {
                                Label("立即检查更新", systemImage: "arrow.down.circle")
                            }
                            .buttonStyle(KOKLinkButtonStyle())
                            Spacer(minLength: 0)
                            Text("当前版本 \(appVersion)")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkMuted)
                        }
                    }
                }
            }

            SettingsSectionHeader("关于")
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsRow("版本") {
                        Text(appVersion)
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(KOKColor.inkSecondary)
                    }
                    if !KOKLegal.icpNumber.isEmpty {
                        SettingsRowDivider()
                        SettingsRow("ICP 备案号") {
                            Text(KOKLegal.icpNumber)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(KOKColor.inkSecondary)
                        }
                    }
                    SettingsRowDivider()
                    SettingsRawRow(verticalPadding: 8) {
                        Button {
                            NSWorkspace.shared.open(KOKLegal.website)
                        } label: {
                            Label("打开官网 openvoice.top", systemImage: "safari")
                        }
                        .buttonStyle(KOKLinkButtonStyle())
                    }
                }
            }

            SettingsSectionHeader("启动")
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
                }
            }
        }
        .onAppear {
            refreshPermissions()
            VoiceShortcutManager.shared.ensureRunning()
        }
        // 去系统设置勾完权限回来，状态要立刻变绿：不能只在 onAppear 刷一次
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
            VoiceShortcutManager.shared.ensureRunning()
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
        case .chat: return "语音提问"
        case .screenshot: return "截图"
        case .speak: return "朗读选中内容"
        }
    }

    private func shortcutHint(_ action: HotKeyAction) -> String {
        switch action {
        case .translate: return "选中任意文字后按下快捷键"
        case .chat: return "点按打开面板，按住说话提问"
        case .screenshot: return "框选屏幕区域，标注后可复制或保存"
        case .speak: return "听选中单词 / 文字的发音，再按一次停止"
        }
    }

    private var allPermissionsGranted: Bool {
        voiceAuthorized && screenRecordingAuthorized && axTrusted
    }

    private var missingPermissionCount: Int {
        (!voiceAuthorized ? 1 : 0) + (!screenRecordingAuthorized ? 1 : 0) + (!axTrusted ? 1 : 0)
    }

    private var screenshotPermissionTitle: String {
        guard let shortcut = hotKeys.shortcut(for: .screenshot)?.displayString else { return "截图" }
        return "截图（\(shortcut)）"
    }

    private var permissionSummaryRow: some View {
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

    private var voiceShortcutRow: some View {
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
    @State private var notice: String?
    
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
            .background(
                KeyMonitor(isRecording: $isRecording, action: action) { key, modifiers in
                    let result = manager.assignShortcut(action, key: key, modifiers: modifiers)
                    switch result {
                    case .applied:
                        notice = nil
                    case .swapped(let other):
                        notice = "已与「\(other.title)」交换"
                    case .swappedWithVoiceInput:
                        notice = "已与「语音输入」交换"
                    }
                }
            )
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
                if let notice {
                    Text(notice)
                        .foregroundStyle(KOKColor.inkSecondary)
                        .lineLimit(2)
                } else {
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
        notice = nil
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
        notice = nil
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
    var onRegister: ((Key, NSEvent.ModifierFlags) -> Void)? = nil
    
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
                    if let onRegister {
                        onRegister(key, modifiers)
                    } else {
                        HotKeyManager.shared.register(action, key: key, modifiers: modifiers)
                    }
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
