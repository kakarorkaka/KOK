//
//  ActionSettingsPage.swift
//  KoK
//
//  设置 ▸ 动作：自然语言动作的编辑、管理、试运行与 JSON 交换。
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ActionSettingsPage: View {
    @ObservedObject private var store = ActionStore.shared
    @ObservedObject private var hotKeys = ActionHotKeys.shared
    @ObservedObject private var router = SettingsRouter.shared

    @State private var editorContext: ActionEditorContext?
    @State private var pendingEditorContext: ActionEditorContext?
    @ObservedObject private var voices = VoiceActionStore.shared
    @ObservedObject private var builtin = HotKeyManager.shared
    @ObservedObject private var dictation = VoiceShortcutManager.shared
    @AppStorage("voice_typing_fn_mode") private var fnMode = VoiceTypingController.FnMode.toggle.rawValue
    @State private var voiceEditor: VoiceActionBinding?
    @State private var voiceCopy: VoiceActionBinding?
    @State private var removingVoice: VoiceActionBinding?
    @State private var trial: KoKAction?
    @State private var expanded = false
    @State private var notice: String?
    @State private var alert: ActionPageAlert?
    @State private var search = ""

    var body: some View {
        SettingsPage("我的动作") {
            HStack {
                Text("动作").font(KOKType.control).foregroundStyle(KOKColor.inkSecondary)
                Spacer()
                TextField("搜索我的动作", text: $search).textFieldStyle(.roundedBorder).frame(width: 175)
                Menu {
                    Button("导入动作…") { importActions() }
                    Button("导出动作…") { exportActions() }.disabled(store.actions.isEmpty)
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("导入与导出")
            }.padding(.horizontal, KOKSettings.rowPaddingH).padding(.top, 12).padding(.bottom, 6)
            if let issue = store.loadIssue ?? voices.issue { ActionInlineIssue(issue) }
            if let notice {
                HStack {
                    Text(notice).font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
                    Spacer()
                    Button { self.notice = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("关闭提示")
                }.padding(.horizontal, KOKSettings.rowPaddingH).padding(.vertical, 5)
            }
            actionsSection
            HStack {
                Button { router.task = .discover } label: { Label("去「发现」添加或创建动作", systemImage: "plus") }
                    .buttonStyle(KOKLinkButtonStyle())
                Spacer()
                Button("动作菜单设置") { expanded.toggle() }.buttonStyle(KOKLinkButtonStyle())
            }.padding(.horizontal, KOKSettings.rowPaddingH).padding(.top, 16)
            if expanded {
                SettingsRow("动作菜单", subtitle: "复制图片或选中文字、网址后，按快捷键或右键点菜单栏的 KoK。") {
                    ActionShortcutPicker(shortcut: paletteShortcutBinding)
                }
                if let issue = hotKeys.paletteIssue { ActionInlineIssue(issue) }
            }
        }
        .onAppear {
            if let message = router.actionNotice {
                notice = message
                router.actionNotice = nil
            }
        }
        .sheet(item: $voiceEditor) { item in VoiceActionCreator(editing: item) { notice = "已保存语音动作。" } }
        .sheet(item: $voiceCopy) { item in
            VoiceActionCreator(initial: item.plan, suggestedName: String(item.name.prefix(44)) + " 副本") { search = ""; notice = "已保存副本。" }
        }
        .sheet(item: $trial) { ActionTrialView(action: $0) }
        .sheet(item: $selectedBuiltin) { action in
            VStack(alignment: .leading, spacing: 16) {
                Text(builtinTitle(action)).font(KOKType.title)
                Text(action.hint ?? "").foregroundStyle(.secondary)
                ShortcutActionRow(action: action, alternative: nil, titleOverride: "快捷键")
                HStack {
                    if action == .chat { Button("提问服务") { selectedBuiltin = nil; router.tab = .models } }
                    if action == .screenshot { Button("屏幕录制权限") { selectedBuiltin = nil; router.tab = .permissions } }
                    Spacer()
                    Button("完成") { selectedBuiltin = nil }.keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width: 450)
        }
        .confirmationDialog("删除语音动作？", isPresented: Binding(get: { removingVoice != nil }, set: { if !$0 { removingVoice = nil } }), titleVisibility: .visible, presenting: removingVoice) { item in
            Button("删除「\(item.name)」", role: .destructive) {
                do { try voices.remove(item.id) } catch { showFailure(title: "无法删除", error: error) }
            }
        }
        .sheet(item: $editorContext, onDismiss: { presentPendingEditorIfNeeded() }) { context in
            ActionEditorSheet(context: context) { saved in
                search = ""
                let name = actionDisplayName(saved)
                let message = context.isNew
                    ? "已添加动作「\(name)」。"
                    : "已保存动作「\(name)」。"
                notice = message
                KOKAccessibility.announce(message)
            }
            .id(context.id)
        }
        .onChange(of: router.actionDraft, initial: true) { _, incoming in
            guard let draft = incoming else { return }
            router.actionDraft = nil
            openIncomingDraft(draft)
        }
        .alert(item: $alert) { item in
            switch item {
            case .failure(let title, let message):
                return Alert(
                    title: Text(title),
                    message: Text(message),
                    dismissButton: .default(Text("好"))
                )

            case .confirmDelete(let id, let name):
                return Alert(
                    title: Text("删除动作「\(name)」？"),
                    message: Text("删除后无法恢复，绑定在这个动作上的快捷键也会被移除。"),
                    primaryButton: .destructive(Text("删除")) {
                        deleteAction(id: id, name: name)
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            }
        }
    }

    // MARK: - 动作菜单

    private var paletteShortcutBinding: Binding<ActionShortcut?> {
        Binding(
            get: { store.paletteShortcut },
            set: { updatePaletteShortcut($0) }
        )
    }

    private func updatePaletteShortcut(_ shortcut: ActionShortcut?) {
        do {
            if let shortcut {
                try ActionHotKeys.shared.check(shortcut, excluding: nil)
            }
            try store.setPaletteShortcut(shortcut)

            let message = shortcut.map { "菜单快捷键已设为 \($0.displayString)。" }
                ?? "已清除菜单快捷键。"
            notice = message
            KOKAccessibility.announce(message)
        } catch {
            showFailure(title: "无法更新菜单快捷键", error: error)
        }
    }

    // MARK: - 我的动作

    private var actionsSection: some View {
        let actions = orderedActions.filter { PersonalSearch.matches(query: search, fields: [$0.name, $0.recipe]) }
        let voiceItems = voices.items.reversed().filter { PersonalSearch.matches(query: search, fields: [$0.name, $0.plan.summary]) }
        let builtins = [HotKeyAction.translate, .screenshot, .chat, .speak].filter {
            PersonalSearch.matches(query: search, fields: [$0.title, $0.hint ?? "", builtinTitle($0)])
        }
        let showInput = PersonalSearch.matches(query: search, fields: ["语音输入", "听写"])
        return SettingsCard {
            VStack(spacing: 0) {
                if showInput {
                    hubRow("语音输入", fnMode == VoiceTypingController.FnMode.hold.rawValue ? "按住说话，松开输入文字" : "按一次开始说话，再按一次输入文字", "waveform",
                        enabled: Binding(get: { dictation.shortcut.isEnabled }, set: toggleDictation),
                        open: { router.task = .voiceInput }) {
                        VoiceShortcutRecorder()
                    } more: { Button("语音输入设置") { router.task = .voiceInput } }
                }
                ForEach(builtins) { action in builtinRow(action) }
                ForEach(voiceItems) { item in voiceRow(item) }
                ForEach(actions) { action in actionRow(action) }
                if !showInput && builtins.isEmpty && voiceItems.isEmpty && actions.isEmpty {
                    SettingsNote("没有匹配的动作，换个词试试。")
                }
            }
        }
    }

    private func toggleDictation(_ enabled: Bool) {
        switch dictation.setEnabled(enabled) {
        case .applied: notice = nil
        case .rejected(let message): notice = message
        case .conflict(let other): notice = "快捷键已用于「\(other.title)」，请重新录制。"
        }
    }

    private func builtinTitle(_ action: HotKeyAction) -> String {
        switch action {
        case .translate: return "划词翻译"
        case .chat: return "选中提问"
        case .screenshot: return "截图"
        case .speak: return "朗读选中文字"
        }
    }
    private func builtinRow(_ action: HotKeyAction) -> some View {
        let icon: [HotKeyAction: String] = [.translate: "character.book.closed", .screenshot: "viewfinder", .chat: "text.bubble", .speak: "speaker.wave.2"]
        let conflict = builtin.conflictedActions.contains(action)
        let hint = conflict ? "快捷键不可用，请点击右侧重新录制" : action.hint ?? "选中文字，按快捷键查看译文"
        let open: () -> Void = {
            if action == .translate { router.task = .translation }
            else { selectedBuiltin = action }
        }
        return hubRow(builtinTitle(action), hint, icon[action] ?? "bolt", enabled: Binding(
            get: { !builtin.disabledActions.contains(action) }, set: { builtin.setEnabled($0, for: action) }
        ), open: open) { ShortcutRecorder(action: action) } more: {
            Button("动作设置", action: open)
            if conflict {
                Button("改用可用的快捷键") { builtin.applySuggestedAlternative(for: action) }
            }
        }
    }

    @State private var selectedBuiltin: HotKeyAction?

    private func hubRow<KeyView: View, Options: View>(_ title: String, _ subtitle: String, _ icon: String,
        enabled: Binding<Bool>, open: @escaping () -> Void,
        @ViewBuilder key: () -> KeyView, @ViewBuilder more: () -> Options) -> some View {
        VStack(spacing: 0) {
            SettingsRowDivider()
            HStack(spacing: 14) {
                Button(action: open) { ActionLabel(title: title, subtitle: subtitle, icon: icon) }
                    .buttonStyle(.plain).opacity(enabled.wrappedValue ? 1 : 0.65)
                key()
                Toggle("启用「\(title)」", isOn: enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                Menu { more() } label: { Image(systemName: "ellipsis").frame(width: 24, height: 26) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("更多操作：\(title)")
            }.padding(.horizontal, KOKSettings.rowPaddingH).frame(minHeight: 65)
        }
    }

    private func voiceRow(_ item: VoiceActionBinding) -> some View {
        let binding = Binding(get: { item.enabled }, set: { enabled in
            if enabled && item.shortcut == nil { voiceEditor = item; return }
            do {
                var changed = item
                changed.enabled = enabled
                if enabled {
                    try hotKeys.check(item.shortcut, excluding: item.id)
                    try changed.verify(backend: VoiceRecognitionSettings.backend, config: EngineManager.shared.selectedChatEngine)
                }
                try voices.save(changed)
            } catch { showFailure(title: "无法更新语音动作", error: error) }
        })
        return hubRow(item.name, hotKeys.issues[item.id] ?? item.plan.summary, item.plan.isTodo ? "checklist" : "mic", enabled: binding,
            open: { voiceEditor = item }) {
            Button(item.shortcut?.displayString ?? "设置快捷键") { voiceEditor = item }.buttonStyle(KOKSubtleButtonStyle())
        } more: {
            Button("编辑与试用") { voiceEditor = item }
            Button("制作副本") { voiceCopy = item }
            Button("删除…", role: .destructive) { removingVoice = item }
        }
    }

    private var orderedActions: [KoKAction] {
        store.actions.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.isPinned != rhs.element.isPinned {
                    return lhs.element.isPinned
                }
                return lhs.offset > rhs.offset
            }
            .map(\.element)
    }

    private func actionRow(_ action: KoKAction) -> some View {
        let name = actionDisplayName(action)
        return hubRow(name, hotKeys.issues[action.id] ?? actionSubtitle(action), action.symbol,
                      enabled: enabledBinding(for: action), open: { trial = action }) {
            ActionShortcutPicker(shortcut: Binding(get: { action.shortcut }, set: { key in
                do {
                    guard var current = currentAction(id: action.id) else { showMissingAction(); return }
                    try hotKeys.check(key, excluding: action.id)
                    current.shortcut = key
                    try store.save(current)
                } catch { showFailure(title: "无法设置快捷键", error: error) }
            }))
        } more: {
            Button("试运行") { trial = action }
            Button("编辑") { editAction(action) }
            Button(action.isPinned ? "取消置顶" : "置顶") { togglePinned(action) }
            Button("制作副本") { duplicateAction(action) }
            Button("导出这个动作…") { exportActions(only: action) }
            Divider()
            Button("删除…", role: .destructive) { alert = .confirmDelete(id: action.id, name: name) }
        }
    }

    private func actionSubtitle(_ action: KoKAction) -> String {
        let prefix = (action.isPinned ? "置顶 · " : "") + (action.allowsReplacement ? "可替换 · " : "")
        return prefix + (action.isLocal ? "本机 · " : "AI · ") + compactText(action.recipe, limit: 30)
    }

    private func enabledBinding(for action: KoKAction) -> Binding<Bool> {
        Binding(
            get: {
                store.actions.first(where: { $0.id == action.id })?.isEnabled
                    ?? action.isEnabled
            },
            set: { updateEnabled(action, to: $0) }
        )
    }

    private func updateEnabled(_ action: KoKAction, to enabled: Bool) {
        guard var current = currentAction(id: action.id) else {
            showMissingAction()
            return
        }
        guard current.isEnabled != enabled else { return }

        let name = actionDisplayName(current)
        if enabled {
            do {
                try ActionHotKeys.shared.check(current.shortcut, excluding: current.id)
            } catch {
                showFailure(title: "无法启用「\(name)」", error: error)
                return
            }
        }

        current.isEnabled = enabled
        do {
            try store.save(current)
            let message = enabled ? "已启用「\(name)」。" : "已停用「\(name)」。"
            notice = message
            KOKAccessibility.announce(message)
        } catch {
            showFailure(title: enabled ? "无法启用「\(name)」" : "无法停用「\(name)」", error: error)
        }
    }

    private func togglePinned(_ action: KoKAction) {
        guard var current = currentAction(id: action.id) else {
            showMissingAction()
            return
        }
        current.isPinned.toggle()

        let name = actionDisplayName(current)
        do {
            try store.save(current)
            let message = current.isPinned
                ? "已将「\(name)」置顶。"
                : "已取消「\(name)」的置顶。"
            notice = message
            KOKAccessibility.announce(message)
        } catch {
            showFailure(title: "无法更新置顶状态", error: error)
        }
    }

    private func duplicateAction(_ action: KoKAction) {
        guard var copy = currentAction(id: action.id) else {
            showMissingAction()
            return
        }
        copy.id = UUID()
        copy.name = availableActionName("\(copy.name) 副本")
        // 快捷键只能绑定一个动作；副本有意不继承，避免保存时占用同一组合。
        copy.shortcut = nil

        do {
            try ActionStore.validate(copy)
            try ActionHotKeys.shared.check(copy.shortcut, excluding: copy.id)
            try store.save(copy)
            let message = "已复制为「\(actionDisplayName(copy))」；副本未复制快捷键。"
            notice = message
            KOKAccessibility.announce(message)
        } catch {
            showFailure(title: "无法复制动作", error: error)
        }
    }

    private func deleteAction(id: UUID, name: String) {
        do {
            try store.remove(id: id)
            let message = "已删除动作「\(name)」。"
            notice = message
            KOKAccessibility.announce(message)
        } catch {
            let message = actionErrorMessage(error)
            // 失败提示要等删除确认框退场后再出现，否则 SwiftUI 会丢掉新 alert。
            DispatchQueue.main.async {
                notice = nil
                alert = .failure(title: "无法删除「\(name)」", message: message)
            }
        }
    }

    private func editAction(_ action: KoKAction) {
        guard let current = currentAction(id: action.id) else {
            showMissingAction()
            return
        }
        presentEditor(
            ActionEditorContext(
                action: current,
                isNew: false,
                title: "编辑动作",
                subtitle: nil
            )
        )
    }

    private func openIncomingDraft(_ incoming: KoKAction) {
        var draft = incoming
        // 通知里是尚未保存的草稿；始终作为新动作打开，避免意外覆盖已有动作。
        draft.id = UUID()
        draft.name = availableActionName(incoming.name)
        presentEditor(
            ActionEditorContext(
                action: draft,
                isNew: true,
                title: "存为我的动作",
                subtitle: "下次选中文字就能用。原文与处理结果不会保存。"
            )
        )
    }

    private func presentEditor(_ context: ActionEditorContext) {
        if editorContext == nil {
            editorContext = context
        } else {
            // 一次只展示一张表单；把后来的草稿留到当前表单关闭后，避免丢掉未保存编辑。
            pendingEditorContext = context
        }
    }

    private func presentPendingEditorIfNeeded() {
        guard let pending = pendingEditorContext else { return }
        pendingEditorContext = nil
        DispatchQueue.main.async {
            editorContext = pending
        }
    }

    private func currentAction(id: UUID) -> KoKAction? {
        store.actions.first(where: { $0.id == id })
    }

    // MARK: - 导入与导出

    private func importActions() {
        let panel = NSOpenPanel()
        panel.title = "导入动作"
        panel.prompt = "导入"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: 5 * 1024 * 1024 + 1) ?? Data()
                let count = try store.importData(data)
                let message = "已导入 \(count) 个动作。导入的动作已停用，快捷键已移除，请检查后再逐项启用。"
                notice = message
                KOKAccessibility.announce(message)
            } catch {
                showFailure(title: "无法导入动作", error: error)
            }
        }
    }

    private func exportActions(only action: KoKAction? = nil) {
        do {
            let data = try store.exportData(only: action?.id)
            let panel = NSSavePanel()
            panel.title = "导出动作"
            panel.prompt = "导出"
            panel.message = "包含名称和处理方法，请先检查敏感信息。不含快捷键、原文或结果。"
            panel.nameFieldStringValue = action.map { "KoK-" + $0.name.replacingOccurrences(of: "/", with: "-") + ".json" } ?? "KoK-动作.json"
            panel.allowedContentTypes = [.json]
            panel.canCreateDirectories = true

            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                do {
                    try data.write(to: url, options: .atomic)
                    let message = "已导出动作到「\(url.lastPathComponent)」。"
                    notice = message
                    KOKAccessibility.announce(message)
                } catch {
                    showFailure(title: "无法导出动作", error: error)
                }
            }
        } catch {
            showFailure(title: "无法导出动作", error: error)
        }
    }

    // MARK: - 错误

    private func showFailure(title: String, error: Error) {
        notice = nil
        alert = .failure(title: title, message: actionErrorMessage(error))
    }

    private func showMissingAction() {
        notice = nil
        alert = .failure(
            title: "动作已不存在",
            message: "这个动作可能已被删除，请重新选择。"
        )
    }
}

// MARK: - 页面状态

private enum ActionPageAlert: Identifiable {
    case failure(title: String, message: String)
    case confirmDelete(id: UUID, name: String)

    var id: String {
        switch self {
        case .failure(let title, let message):
            return "failure-\(title)-\(message)"
        case .confirmDelete(let id, _):
            return "delete-\(id.uuidString)"
        }
    }
}

struct ActionEditorContext: Identifiable {
    let id = UUID()
    let action: KoKAction
    let isNew: Bool
    let title: String
    let subtitle: String?
}

// MARK: - 编辑表单

struct ActionEditorSheet: View {
    let context: ActionEditorContext
    let onSaved: (KoKAction) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var instruction: String
    @State private var local: Bool
    @State private var steps: [ActionTextStep]
    @State private var shortcut: ActionShortcut?
    @State private var isEnabled: Bool
    @State private var isPinned: Bool
    @State private var allowsReplacement: Bool
    @State private var trialAction: KoKAction?
    @State private var failureMessage: String?

    init(context: ActionEditorContext, onSaved: @escaping (KoKAction) -> Void) {
        self.context = context
        self.onSaved = onSaved
        let action = context.action
        _name = State(initialValue: action.name)
        _instruction = State(initialValue: action.instruction)
        _local = State(initialValue: action.isLocal)
        _steps = State(initialValue: action.localSteps ?? [])
        _shortcut = State(initialValue: action.shortcut)
        _isEnabled = State(initialValue: action.isEnabled)
        _isPinned = State(initialValue: action.isPinned)
        _allowsReplacement = State(initialValue: action.allowsReplacement)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            ScrollView {
                SettingsCard {
                    formFields
                }
                .padding(.horizontal, 20)
                .padding(.top, 2)
                .padding(.bottom, 14)
            }

            footer
        }
        .frame(width: 580, height: 552)
        .background(KOKColor.windowFallback)
        .environment(\.kokSettingsFlat, false)
        .sheet(item: $trialAction) { action in
            ActionTrialView(action: action)
        }
        .alert(
            "未能完成操作",
            isPresented: Binding(
                get: { failureMessage != nil },
                set: { if !$0 { failureMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) {
                failureMessage = nil
            }
        } message: {
            Text(failureMessage ?? "")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(context.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(KOKColor.ink)
                .accessibilityAddTraits(.isHeader)

            if let subtitle = context.subtitle {
                Text(subtitle)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(KOKColor.inkSecondary)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                Text(context.action.tool?.guide ?? (local ? "文字选区 → 本机处理 → 预览结果" : "文字选区 → 当前提问服务 → 预览结果"))
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private var formFields: some View {
        VStack(spacing: 0) {
            SettingsFieldRow("名称") {
                SettingsTextField(placeholder: "例如：提炼要点", text: $name)
                    .accessibilityLabel("动作名称")
            }

            SettingsRowDivider()

            if let tool = context.action.tool {
                SettingsRow("本机处理", subtitle: tool.summary) { Image(systemName: tool.symbol) }
            } else {
                SettingsFieldRow("处理方式") {
                    Picker("处理方式", selection: $local) {
                        Text("AI 要求").tag(false)
                        Text("本机步骤").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 192)
                }
                SettingsRowDivider()
                if local {
                    SettingsFieldRow("按顺序处理") { LocalRecipeEditor(steps: $steps) }
                } else {
                    SettingsFieldRow("要求") {
                        VStack(alignment: .leading, spacing: 6) {
                            SettingsTextEditor(text: $instruction, height: 118)
                                .accessibilityLabel("动作要求")
                            if let suggestion = ActionTextStep.suggest(instruction) {
                                Button("改用本机步骤：" + suggestion.map(\.title).joined(separator: " → ")) {
                                    steps = suggestion; local = true
                                }.buttonStyle(KOKLinkButtonStyle())
                            } else {
                                Text("例如：把这段话改成一封简短、礼貌的邮件，只返回正文。")
                                    .font(KOKType.caption).foregroundStyle(KOKColor.inkMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            SettingsRowDivider()

            SettingsFieldRow("快捷键") {
                ActionShortcutPicker(shortcut: $shortcut)
            }

            if shortcut != nil, context.action.tool?.needsImage == true {
                SettingsNote("按下快捷键后在本机读取剪贴板上的图片。")
                    .padding(.horizontal, 12).padding(.bottom, 10)
            } else if shortcut != nil {
                SettingsNote(local ? "按下快捷键后直接在本机处理已核实的选中文字。" : "按下快捷键时，已核实的选中文字和动作要求会直接发给当前提问服务。只想手动确认？请清除快捷键，改用动作菜单。")
                    .padding(.horizontal, 12).padding(.bottom, 10)
            }

            SettingsRowDivider()

            SettingsToggleRow(
                "启用动作",
                subtitle: "保存后可从动作菜单使用，并响应绑定的快捷键。",
                isOn: $isEnabled
            )

            if context.action.tool == nil {
                SettingsRowDivider()
                SettingsToggleRow(
                    "允许替换原文",
                    subtitle: "仅在可编辑的原选区显示「替换原处」，由你确认后写回。",
                    isOn: $allowsReplacement
                )
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                startTrial()
            } label: {
                Label("试运行…", systemImage: "play")
            }
            .buttonStyle(KOKSubtleButtonStyle())
            .help("用自己的示例检查结果，不替换原文")

            Spacer(minLength: 8)

            Button("取消") {
                dismiss()
            }
            .buttonStyle(KOKSubtleButtonStyle())
            .keyboardShortcut(.cancelAction)

            Button(context.isNew ? "添加动作" : "保存") {
                save()
            }
            .buttonStyle(KOKPrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
            .disabled(draft.name.isEmpty || (draft.tool == nil && (local ? steps.isEmpty : draft.instruction.isEmpty)))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(KOKColor.hairline)
                .frame(height: 1)
        }
    }

    private var draft: KoKAction {
        var action = KoKAction(
            id: context.action.id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            instruction: local ? "" : instruction.trimmingCharacters(in: .whitespacesAndNewlines),
            shortcut: shortcut,
            isEnabled: isEnabled,
            isPinned: isPinned,
            allowsReplacement: allowsReplacement
        )
        action.tool = context.action.tool
        action.localSteps = local && action.tool == nil ? steps : nil
        return action
    }

    private func startTrial() {
        let candidate = draft
        do {
            try ActionStore.validate(candidate)
            trialAction = candidate
        } catch {
            failureMessage = actionErrorMessage(error)
        }
    }

    private func save() {
        let candidate = draft
        do {
            try ActionStore.validate(candidate)
            try ActionHotKeys.shared.check(candidate.shortcut, excluding: candidate.id)
            try ActionStore.shared.save(candidate)
            onSaved(candidate)
            dismiss()
        } catch {
            failureMessage = actionErrorMessage(error)
        }
    }
}

// MARK: - 小组件

private struct LocalRecipeEditor: View {
    @Binding var steps: [ActionTextStep]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(spacing: 10) {
                    Text("\(index + 1)").font(KOKType.caption.monospacedDigit()).foregroundStyle(KOKColor.inkMuted)
                    Text(step.title).font(KOKType.control)
                    Spacer()
                    Button { if index > 0, steps.indices.contains(index) { steps.swapAt(index, index - 1) } } label: {
                        Image(systemName: "arrow.up")
                    }.disabled(index == 0).help("上移").accessibilityLabel("上移\(step.title)")
                    Button { if steps.indices.contains(index + 1) { steps.swapAt(index, index + 1) } } label: {
                        Image(systemName: "arrow.down")
                    }.disabled(index + 1 == steps.count).help("下移").accessibilityLabel("下移\(step.title)")
                    Button { if steps.indices.contains(index) { steps.remove(at: index) } } label: {
                        Image(systemName: "minus.circle")
                    }.help("移除").accessibilityLabel("移除\(step.title)")
                }.buttonStyle(.plain).padding(8)
                    .background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8))
            }
            Menu {
                ForEach(ActionTextStep.allCases, id: \.self) { step in
                    Button(step.title) { if steps.count < 8 { steps.append(step) } }
                }
            } label: { Label("添加步骤", systemImage: "plus") }
                .fixedSize().disabled(steps.count >= 8)
            Text("最多 8 步 · 不发送原文，不消耗 AI 额度").font(KOKType.caption).foregroundStyle(KOKColor.inkMuted)
        }
    }
}

private struct ActionInlineIssue: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5))
                .foregroundStyle(KOKColor.warning)
                .padding(.top, 1)
                .accessibilityHidden(true)

            Text(text)
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, KOKSettings.rowPaddingH)
        .padding(.bottom, KOKSettings.rowPaddingV)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("快捷键提示：\(text)")
    }
}

// MARK: - 文案与校验辅助

private let actionNameLimit = 32
private let actionNameLocale = Locale(identifier: "en_US_POSIX")

private func actionDisplayName(_ action: KoKAction) -> String {
    let trimmed = action.name.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? "未命名动作" : trimmed
}

private func compactText(_ text: String, limit: Int) -> String {
    let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    guard collapsed.count > limit else { return collapsed }
    return String(collapsed.prefix(limit)) + "…"
}

private func actionErrorMessage(_ error: Error) -> String {
    if let localized = error as? LocalizedError,
       let description = localized.errorDescription,
       !description.isEmpty {
        if let suggestion = localized.recoverySuggestion, !suggestion.isEmpty {
            return "\(description)\n\(suggestion)"
        }
        return description
    }

    let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
    return description.isEmpty ? "发生未知错误，请稍后重试。" : description
}

private func normalizedActionName(_ name: String) -> String {
    name.trimmingCharacters(in: .whitespacesAndNewlines)
        .precomposedStringWithCompatibilityMapping
        .folding(
            options: [.caseInsensitive, .widthInsensitive],
            locale: actionNameLocale
        )
}

/// 为复制、模板和外部草稿挑一个不重名且不超过本机存储上限的名称。
func availableActionName(_ requested: String) -> String {
    let trimmed = requested.trimmingCharacters(in: .whitespacesAndNewlines)
    let base = String(trimmed.prefix(actionNameLimit))
    guard !base.isEmpty else { return "" }

    let taken = Set(ActionStore.shared.actions.map { normalizedActionName($0.name) })
    if !taken.contains(normalizedActionName(base)) {
        return base
    }

    var number = 2
    while true {
        let suffix = "（\(number)）"
        let prefix = String(base.prefix(max(0, actionNameLimit - suffix.count)))
        let candidate = prefix + suffix
        if !taken.contains(normalizedActionName(candidate)) {
            return candidate
        }
        number += 1
    }
}
