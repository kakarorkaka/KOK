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

/// 设置分五页：通用设置 / 权限及偏好 / 模型配置 / 高级 / 个人数据。
/// 侧栏只留这五个入口——每页只回答一件事，不再有「显示全部设置」这种模式开关。
enum SettingsTab: String, Hashable, CaseIterable {
    case general, permissions, models, advanced, personal

    var title: String {
        switch self {
        case .general: return "通用设置"
        case .permissions: return "权限及偏好"
        case .models: return "模型配置"
        case .advanced: return "高级"
        case .personal: return "个人数据"
        }
    }

    var iconName: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .permissions: return "lock.shield"
        case .models: return "cpu"
        case .advanced: return "ellipsis.circle"
        case .personal: return "person.crop.circle"
        }
    }
}

/// 设置窗口要落在哪一页：引导卡、面板错误条里的「打开设置」都可能指定。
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
                        GeneralSettingsPage()
                    case .permissions:
                        PermissionsPreferencesPage()
                    case .models:
                        ModelConfigPage()
                    case .advanced:
                        AdvancedSettingsTab()
                    case .personal:
                        PersonalDataPage()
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
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    SettingsSidebarItem(
                        tab: tab,
                        selection: $selection,
                        focusedTab: $focusedTab
                    )
                }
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
