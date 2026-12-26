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

/// 设置窗口的两层：默认只显示「设置」这一页（极简），打开「显示全部设置」后才是原来五个入口。
enum SettingsTab: String, Hashable, CaseIterable {
    case simple, general, voice, engine, profile, advanced

    var title: String {
        switch self {
        case .simple: return "设置"
        case .general: return "通用"
        case .voice: return "语音"
        case .engine: return "服务"
        case .profile: return "个人"
        case .advanced: return "高级"
        }
    }

    var iconName: String {
        switch self {
        case .simple: return "gearshape"
        case .general: return "slider.horizontal.3"
        case .voice: return "waveform"
        case .engine: return "server.rack"
        case .profile: return "person.crop.circle"
        case .advanced: return "ellipsis.circle"
        }
    }

    /// 极简模式只有一页；全部设置模式保留原来的五个入口，一个都不删。
    static func visibleTabs(showAll: Bool) -> [SettingsTab] {
        showAll ? [.general, .voice, .engine, .profile, .advanced] : [.simple]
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
    /// 侧栏底部的「显示全部设置」；默认关掉，普通用户只看到极简页。
    /// 只有用户亲手拨开关才写进偏好；深链（面板「去设置」）和极简页的「更换」只在本次打开期间临时展开，
    /// 否则点一次错误条就会被永久锁在复杂视图里。
    @AppStorage("settings_show_all") private var showAllPersisted = false
    @State private var sessionFull = false
    @State private var selection: SettingsTab = SettingsRouter.shared.tab

    private var showAll: Bool { showAllPersisted || sessionFull }
    private var visibleTabs: [SettingsTab] { SettingsTab.visibleTabs(showAll: showAll) }

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(
                selection: $selection,
                tabs: visibleTabs,
                showAll: Binding(get: { showAll }, set: { setShowAll($0) })
            )

            ZStack {
                LinearGradient(
                    colors: [KOKColor.paperTop, KOKColor.paperBottom],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                Group {
                    switch selection {
                    case .simple:
                        SimpleSettingsView(onOpenFull: { openFull($0) })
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
        .onAppear { land(on: router.tab) }
        .onChange(of: router.tab) { _, newValue in land(on: newValue) }
        // 把用户的手动切换回写：否则窗口开着、用户手动切过页签之后，
        // 面板里的「去设置」就切不到目标页签了
        .onChange(of: selection) { oldValue, newValue in
            // 避免与上面的反向同步互相赋值：同一个值不重复写。
            if router.tab != newValue { router.tab = newValue }
            if oldValue != newValue { KOKAccessibility.announce(newValue.title) }
        }
    }

    /// 落到指定页签：极简模式下被要求去某个详细页（面板错误条、引导卡）时，
    /// 临时展开全部设置，否则用户点了「去设置」却什么也看不到。
    private func land(on tab: SettingsTab) {
        if tab == .simple {
            if selection != .simple { selection = .simple }
            return
        }
        if !showAll { sessionFull = true }
        if selection != tab { selection = tab }
    }

    /// 极简页上的「更换 / 去设置 / 查看」：临时展开全部设置并落在对应页。
    private func openFull(_ tab: SettingsTab) {
        sessionFull = true
        selection = tab
    }

    /// 侧栏开关：这是唯一会写进偏好的入口——用户明确表了态。
    /// 关掉时回到极简页；打开时如果还停在极简页，就落到「通用」。
    private func setShowAll(_ newValue: Bool) {
        sessionFull = newValue
        showAllPersisted = newValue
        if newValue {
            if selection == .simple { selection = .general }
        } else {
            selection = .simple
        }
        KOKAccessibility.announce(newValue ? "已显示全部设置" : "已切换到极简设置")
    }
}

private struct SettingsSidebar: View {
    @Binding var selection: SettingsTab
    let tabs: [SettingsTab]
    @Binding var showAll: Bool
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
                ForEach(tabs.filter { $0 != .advanced }, id: \.self) { tab in
                    SettingsSidebarItem(
                        tab: tab,
                        tabs: tabs,
                        selection: $selection,
                        focusedTab: $focusedTab
                    )
                }

                if tabs.contains(.advanced) {
                    Rectangle()
                        .fill(KOKColor.chromeHairline)
                        .frame(height: 1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)

                    SettingsSidebarItem(
                        tab: .advanced,
                        tabs: tabs,
                        selection: $selection,
                        focusedTab: $focusedTab
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 28)

            Spacer(minLength: 12)

            // 两层结构的入口：默认关掉，普通用户只看到极简页。
            Toggle(isOn: $showAll) {
                Text("显示全部设置")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(KOKColor.chromeTextSecondary)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            .accessibilityLabel("显示全部设置")
            .accessibilityHint("打开后显示通用、语音、服务、个人、高级五个入口")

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
    let tabs: [SettingsTab]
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
    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    var body: some View {
        SettingsPage("通用", subtitle: "快捷键、权限与启动行为") {
            // 快捷键 / 权限 / 开机自启 / 自动更新与极简页共用同一批部件，避免两套实现走偏。
            ShortcutSettingsSection()

            PermissionSettingsSection()

            HealthCenterSection()

            SettingsSectionHeader("更新", hint: "自动检查已\(UpdaterBridge.automaticChecksEnabled ? "开启" : "关闭")")
            SettingsCard {
                VStack(spacing: 0) {
                    AutomaticUpdateRow()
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
                    LaunchAtLoginRow()
                }
            }
        }
        .onAppear {
            VoiceShortcutManager.shared.ensureRunning()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            VoiceShortcutManager.shared.ensureRunning()
        }
    }
}

// MARK: - 快捷键录制器

struct ShortcutRecorder: View {
    var action: HotKeyAction = .translate
    
    @ObservedObject var manager = HotKeyManager.shared
    @State private var isRecording = false
    @State private var notice: String?
    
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
            }
            
            if let notice {
                Text(notice)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .lineLimit(2)
                    .font(KOKType.caption)
                    .fixedSize()
            }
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
    
    func startRecording() {
        guard !isRecording else { return }
        notice = nil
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
