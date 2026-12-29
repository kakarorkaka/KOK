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

enum SettingsTab: String, Hashable, CaseIterable {
    case general, models, permissions, personal, advanced

    var title: String {
        switch self {
        case .general: return "通用"
        case .permissions: return "权限"
        case .models: return "服务"
        case .advanced: return "高级"
        case .personal: return "历史与词典"
        }
    }

    var iconName: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .permissions: return "lock.shield"
        case .models: return "square.stack.3d.up"
        case .advanced: return "ellipsis.circle"
        case .personal: return "clock.arrow.circlepath"
        }
    }
}

/// 最常用的两件事单独成入口，直接可点。
/// 不并入 `SettingsTab`：五个页签与外部旧路由保持不变。
enum SettingsTask: String, Hashable, CaseIterable {
    case translation, voiceInput

    var title: String {
        switch self {
        case .translation: return "翻译"
        case .voiceInput: return "语音输入"
        }
    }

    var iconName: String {
        switch self {
        case .translation: return "character.book.closed"
        case .voiceInput: return "mic"
        }
    }
}

/// 设置窗口要落在哪一页：引导卡、面板错误条里的「打开设置」都可能指定。
final class SettingsRouter: ObservableObject {
    static let shared = SettingsRouter()
    /// 旧页签路由。再次赋值（即使还是同一页）会退出任务页，
    /// 这样面板里的「去设置」不会因为设置正停在任务页而失效。
    @Published var tab: SettingsTab = .general {
        didSet {
            if task != nil { task = nil }
        }
    }
    /// 任务入口；nil 时展示 `tab` 对应的页。
    @Published var task: SettingsTask?
}

struct SettingsView: View {
    @ObservedObject private var router = SettingsRouter.shared

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(selection: $router.tab, task: $router.task)

            ZStack {
                LinearGradient(
                    colors: [KOKColor.paperTop, KOKColor.paperBottom],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                Group {
                    switch route {
                    case .tab(.general):
                        GeneralSettingsPage()
                    case .tab(.permissions):
                        PermissionsPage()
                    case .tab(.models):
                        ModelConfigPage()
                    case .tab(.advanced):
                        AdvancedSettingsTab()
                    case .tab(.personal):
                        PersonalDataPage()
                    case .task(.translation):
                        TranslationSettingsPage()
                    case .task(.voiceInput):
                        VoiceInputSettingsPage()
                    }
                }
                .transition(.opacity)
                .padding(.top, KOKSettingsWindow.chromeTopInset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .kokAnimation(KOKMotion.surface, value: route)
        }
        .frame(minWidth: KOKSettingsWindow.minWidth, minHeight: KOKSettingsWindow.minHeight)
        .background(Color.clear)
        .ignoresSafeArea()
        .tint(KOKAccent.base)
        .onChange(of: route) { _, newValue in
            KOKAccessibility.announce(newValue.title)
        }
    }

    private var route: SettingsSidebarEntry {
        if let task = router.task { return .task(task) }
        return .tab(router.tab)
    }
}


private struct SettingsSidebar: View {
    @Binding var selection: SettingsTab
    @Binding var task: SettingsTask?
    @FocusState private var focusedEntry: SettingsSidebarEntry?

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "5.10"
    }

    private var entries: [SettingsSidebarEntry] {
        SettingsTask.allCases.map(SettingsSidebarEntry.task)
            + SettingsTab.allCases.map(SettingsSidebarEntry.tab)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("KoK")
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(KOKColor.chromeText)
                .padding(.horizontal, 22)
                .padding(.top, KOKSettingsWindow.chromeTopInset + 22)

            VStack(alignment: .leading, spacing: 4) {
                sidebarGroupTitle("快捷设置")
                ForEach(SettingsTask.allCases, id: \.self) { item in
                    SettingsSidebarItem(
                        entry: .task(item),
                        isSelected: task == item,
                        onSelect: { select(.task(item)) },
                        onMove: { moveFocus(from: .task(item), by: $0) },
                        focusedEntry: $focusedEntry
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 22)

            VStack(alignment: .leading, spacing: 4) {
                sidebarGroupTitle("全部设置")
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    SettingsSidebarItem(
                        entry: .tab(tab),
                        isSelected: task == nil && selection == tab,
                        onSelect: { select(.tab(tab)) },
                        onMove: { moveFocus(from: .tab(tab), by: $0) },
                        focusedEntry: $focusedEntry
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 18)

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

    private func sidebarGroupTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.3)
            .foregroundStyle(KOKColor.chromeTextMuted)
            .padding(.horizontal, 12)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private func select(_ entry: SettingsSidebarEntry) {
        switch entry {
        case .task(let task):
            self.task = task
        case .tab(let tab):
            // 从任务页点回当前页签时 selection 的值不变，这里必须显式退出任务页。
            task = nil
            selection = tab
        }
    }

    /// 上下键在任务入口与旧页签之间连续移动。
    private func moveFocus(from entry: SettingsSidebarEntry, by offset: Int) {
        guard let current = entries.firstIndex(of: entry) else { return }
        let nextIndex = current + offset
        guard entries.indices.contains(nextIndex) else { return }
        let next = entries[nextIndex]
        focusedEntry = next
        select(next)
    }
}

private enum SettingsSidebarEntry: Hashable {
    case task(SettingsTask)
    case tab(SettingsTab)

    var title: String {
        switch self {
        case .task(let task): return task.title
        case .tab(let tab): return tab.title
        }
    }

    var iconName: String {
        switch self {
        case .task(let task): return task.iconName
        case .tab(let tab): return tab.iconName
        }
    }
}

private struct SettingsSidebarItem: View {
    let entry: SettingsSidebarEntry
    let isSelected: Bool
    let onSelect: () -> Void
    let onMove: (Int) -> Void
    @FocusState.Binding var focusedEntry: SettingsSidebarEntry?

    @State private var hovering = false

    private var isFocused: Bool { focusedEntry == entry }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                Image(systemName: entry.iconName)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 14, weight: .regular))
                    .frame(width: 18, height: 18)
                    .foregroundStyle(isSelected ? KOKColor.chromeText : KOKColor.chromeTextSecondary)
                    .accessibilityHidden(true)

                Text(entry.title)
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
        .focused($focusedEntry, equals: entry)
        .onKeyPress(.upArrow) { onMove(-1); return .handled }
        .onKeyPress(.downArrow) { onMove(1); return .handled }
        .foregroundStyle(isSelected ? KOKColor.chromeText : KOKColor.chromeTextSecondary)
        .onHover { hovering = $0 }
        .kokAnimation(KOKMotion.feedback, value: hovering)
        .accessibilityLabel(entry.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
