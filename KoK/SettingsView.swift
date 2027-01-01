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
        case .permissions: return "权限与隐私"
        case .models: return "AI 服务"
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

/// 翻译保留动作详情深链接，语音在侧栏有独立入口。
/// 不并入 `SettingsTab`：五个页签与外部旧路由保持不变。
enum SettingsTask: String, Hashable, CaseIterable {
    case actions, discover, translation, voiceInput

    static let navigation: [Self] = [.actions, .discover]
    var parent: Self { self == .translation ? .actions : self }

    var title: String {
        switch self {
        case .actions: return "我的动作"
        case .discover: return "发现"
        case .translation: return "翻译"
        case .voiceInput: return "语音"
        }
    }

    var iconName: String {
        switch self {
        case .actions: return "square.stack"
        case .discover: return "safari"
        case .translation: return "character.book.closed"
        case .voiceInput: return "mic"
        }
    }
}

/// 设置窗口要落在哪一页：引导卡、面板错误条里的「打开设置」都可能指定。
final class SettingsRouter: ObservableObject {
    static let shared = SettingsRouter()
    var showGuide: (() -> Void)?
    /// 旧页签路由。再次赋值（即使还是同一页）会退出任务页，
    /// 这样面板里的「去设置」不会因为设置正停在任务页而失效。
    @Published var tab: SettingsTab = .general {
        didSet {
            if task != nil { task = nil }
        }
    }
    /// 任务入口；nil 时展示 `tab` 对应的页。
    @Published var task: SettingsTask? = .actions
    @Published var actionDraft: KoKAction?
    @Published var createAction = false
    var discoveryQuery: String?
    var actionNotice: String?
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
                    case .task(.actions):
                        ActionSettingsPage()
                    case .task(.discover):
                        ActionDiscoveryPage()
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
        guard !KoKStorage.isTesting else { return "7.0" }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "7.0"
    }

    private var entries: [SettingsSidebarEntry] {
        SettingsTask.navigation.map(SettingsSidebarEntry.task)
            + SettingsSidebarEntry.preferences
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                KOKBrandMark(size: 30).accessibilityHidden(true)
                Text("KoK").font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(KOKColor.chromeText)
                Text("v\(version)").font(KOKType.caption)
                    .foregroundStyle(KOKColor.chromeTextMuted)
            }
            .padding(.horizontal, 18)
            .padding(.top, KOKSettingsWindow.chromeTopInset + 16)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(SettingsTask.navigation, id: \.self) { item in
                    SettingsSidebarItem(
                        entry: .task(item),
                        isSelected: task?.parent == item,
                        onSelect: { select(.task(item)) },
                        onMove: { moveFocus(from: .task(item), by: $0) },
                        focusedEntry: $focusedEntry
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 22)

            VStack(alignment: .leading, spacing: 4) {
                Divider().padding(.horizontal, 11).padding(.bottom, 12)
                ForEach(SettingsSidebarEntry.preferences, id: \.self) { entry in
                    SettingsSidebarItem(
                        entry: entry,
                        isSelected: entry == (task.map(SettingsSidebarEntry.task) ?? .tab(selection)),
                        onSelect: { select(entry) },
                        onMove: { moveFocus(from: entry, by: $0) },
                        focusedEntry: $focusedEntry
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 18)

            Spacer(minLength: 12)

            Button { select(.tab(.models)) } label: {
                HStack(spacing: 9) {
                    Image(systemName: "gauge.with.dots.needle.50percent")
                    Text("套餐与额度").font(KOKType.control)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption2)
                }
                .padding(12).foregroundStyle(KOKColor.chromeText)
                .background(KOKColor.chromeFill, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, 12).padding(.bottom, 16)
            .help("查看 KoK 内置服务用量，或兑换 Pro")
        }
        .frame(width: KOKSettings.sidebarWidth, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(KOKColor.surfaceSubtle)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(KOKColor.chromeHairline)
                .frame(width: 1)
        }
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

enum SettingsSidebarEntry: Hashable {
    static let preferences: [Self] = [
        .tab(.general), .task(.voiceInput), .tab(.models), .tab(.personal), .tab(.permissions), .tab(.advanced)
    ]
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
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? KOKColor.chromeText : KOKColor.chromeTextSecondary)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? KOKColor.pressedFill : (hovering ? KOKColor.hoverFill : Color.clear))
            }
            .overlay {
                if isFocused {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.accentColor, lineWidth: 2)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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
    @FocusState private var recorderFocused: Bool
    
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
                if !isRecording && manager.shortcut(for: action) == nil {
                    Text("设置快捷键").font(KOKType.label)
                } else {
                    KOKShortcutRecorderLabel(
                        shortcut: keyString,
                        isRecording: isRecording,
                        recordingTitle: "请输入快捷键…"
                    )
                }
            }
            .buttonStyle(KOKShortcutRecorderButtonStyle(isRecording: isRecording, isFocused: recorderFocused))
            .focusEffectDisabled()
            .focused($recorderFocused)
            .help(action.isOptional ? "录制后启用此快捷键" : "点击重新录制")
            .accessibilityLabel(isRecording ? "请输入新的快捷键" :
                (manager.shortcut(for: action) == nil ? "设置\(action.title)快捷键" : "当前快捷键 \(keyString)，点击重新录制"))
            
            if isRecording {
                Button("取消") { cancelRecording() }
                    .buttonStyle(KOKLinkButtonStyle())
            }
            
            if let notice {
                Text(notice)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .lineLimit(2)
                    .font(KOKType.caption)
                    .fixedSize()
            }
        }
        .onDisappear { cancelRecording() }
    }

    private func startRecording() {
        guard !isRecording, let window = NSApp.keyWindow else { return }
        notice = nil
        ShortcutRecordingSession.shared.start(window: window, action: action, onEnd: {
            isRecording = false
        }) { captured in
            guard case .hotKey(let key, let modifiers) = captured else { return }
            switch manager.assignShortcut(action, key: key, modifiers: modifiers) {
            case .rejected(let reason): notice = reason
            case .applied: notice = nil
            case .swapped(let other): notice = "已与「\(other.title)」交换"
            case .swappedWithVoiceInput: notice = "已与「语音输入」交换"
            }
        }
        isRecording = true
    }

    private func cancelRecording() {
        if isRecording { ShortcutRecordingSession.shared.cancel() }
    }
}
