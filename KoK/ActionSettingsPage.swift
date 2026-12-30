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
    @State private var templates: [KoKAction] = ActionStore.templates
    @State private var notice: String?
    @State private var alert: ActionPageAlert?
    @State private var search = ""

    var body: some View {
        SettingsPage("动作") {
            if let issue = store.loadIssue {
                ActionCallout(
                    issue,
                    title: "动作数据提示",
                    systemImage: "exclamationmark.triangle.fill",
                    tint: KOKColor.danger
                )
                .padding(.horizontal, KOKSettings.rowPaddingH)
                .padding(.top, 16)
            }

            if let notice {
                ActionCallout(
                    notice,
                    systemImage: "checkmark.circle.fill",
                    tint: KOKColor.success
                )
                .padding(.horizontal, KOKSettings.rowPaddingH)
                .padding(.top, 16)
            }

            menuSection
            actionsSection
            transferSection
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

    private var menuSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("从一句要求开始")

            SettingsCard {
                SettingsRawRow(verticalPadding: 14) {
                    HStack(spacing: 14) {
                        Image(systemName: "wand.and.stars").font(.system(size: 20))
                            .foregroundStyle(KOKAccent.strong).frame(width: 42, height: 42)
                            .background(KOKAccent.base.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 5) {
                            Text("去空行 → 去重 → 加序号").font(KOKType.label.weight(.semibold))
                            Text("先试一次，满意就存为自己的动作。示例在本机处理。")
                                .font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
                        }
                        Spacer(minLength: 6)
                        Button("试一试") { ActionPanelController.shared.showManual(recipe: true) }
                            .buttonStyle(KOKPrimaryButtonStyle(height: 30))
                    }
                }

                SettingsRowDivider()

                SettingsRow("动作菜单", subtitle: "选中文字，按快捷键或右键点菜单栏的 KoK。可以选动作，也可以直接说出要求。") {
                    ActionShortcutPicker(shortcut: paletteShortcutBinding)
                }
            }

            if let issue = hotKeys.paletteIssue {
                ActionCallout(
                    issue,
                    title: "菜单快捷键尚未生效",
                    systemImage: "exclamationmark.triangle.fill",
                    tint: KOKColor.warning
                )
                .padding(.horizontal, KOKSettings.rowPaddingH)
                .padding(.top, 8)
            }
        }
    }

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
        return VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader(
                "我的动作",
                hint: actions.isEmpty ? nil : "\(actions.count) 个"
            )

            SettingsCard {
                SettingsRawRow(verticalPadding: 10) {
                    HStack(spacing: 6) {
                        Button {
                            newAction()
                        } label: {
                            Label("新建动作", systemImage: "plus")
                                .font(KOKType.label.weight(.semibold))
                        }
                        .buttonStyle(KOKSubtleButtonStyle())

                        Menu {
                            Button("整理待办 · 本机") {
                                openTemplate(.local([.removeEmptyLines, .uniqueLines, .numbered], name: "整理待办"))
                            }
                            Button("清理行首尾空白 · 本机") {
                                openTemplate(.local([.trimLines, .removeEmptyLines], name: "清理行首尾空白"))
                            }
                            Divider()
                            ForEach(templates) { template in
                                Button(template.name) {
                                    openTemplate(template)
                                }
                            }
                        } label: {
                            Label("从模板添加", systemImage: "square.stack")
                                .font(KOKType.label.weight(.semibold))
                                .foregroundStyle(KOKAccent.strong)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .disabled(templates.isEmpty)
                        .help("从模板开始，先检查再保存")
                        .accessibilityLabel("从模板添加")

                        Spacer(minLength: 0)
                        if !store.actions.isEmpty {
                            TextField("搜索我的动作", text: $search).textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 155).accessibilityLabel("搜索我的动作")
                        }
                    }
                }

                SettingsRowDivider()

                if actions.isEmpty {
                    SettingsRawRow(verticalPadding: 16) {
                        Text(store.actions.isEmpty ? "还没有动作。新建一个，或从模板添加。" : "没有匹配的动作，换个词试试。")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkMuted)
                    }
                } else {
                    ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                        if index > 0 {
                            SettingsRowDivider()
                        }
                        actionRow(action)
                    }
                }
            }

            SettingsNote("点 … 可制作副本或单独导出。停用后不在菜单中显示，也不响应快捷键。")
        }
    }

    private var orderedActions: [KoKAction] {
        store.actions.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.isPinned != rhs.element.isPinned {
                    return lhs.element.isPinned
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private func actionRow(_ action: KoKAction) -> some View {
        let name = actionDisplayName(action)
        return VStack(alignment: .leading, spacing: 0) {
            SettingsRow(name, subtitle: actionSubtitle(action)) {
                HStack(spacing: 2) {
                    if let shortcut = action.shortcut {
                        KOKShortcutKeys(shortcut: shortcut.displayString)
                            .accessibilityLabel("快捷键 \(shortcut.displayString)")
                    }

                    Toggle("", isOn: enabledBinding(for: action))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .help(action.isEnabled ? "停用「\(name)」" : "启用「\(name)」")
                        .accessibilityLabel("启用「\(name)」")

                    Button("编辑") {
                        editAction(action)
                    }
                    .buttonStyle(KOKLinkButtonStyle())
                    .help("编辑「\(name)」")
                    .accessibilityLabel("编辑「\(name)」")

                    Menu {
                        Button(action.isPinned ? "取消置顶" : "置顶") { togglePinned(action) }
                        Button("制作副本") { duplicateAction(action) }
                        Button("导出这个动作…") { exportActions(only: action) }
                        Divider()
                        Button("删除…", role: .destructive) { alert = .confirmDelete(id: action.id, name: name) }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(width: 26, height: 24)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("更多操作").accessibilityLabel("更多操作：\(name)")
                }
            }

            if let issue = hotKeys.issues[action.id] {
                ActionInlineIssue(issue)
            }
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

    private func newAction() {
        presentEditor(
            ActionEditorContext(
                action: KoKAction(name: "", instruction: ""),
                isNew: true,
                title: "新建动作",
                subtitle: nil
            )
        )
    }

    private func openTemplate(_ template: KoKAction) {
        var draft = template
        draft.id = UUID()
        draft.name = availableActionName(template.name)
        presentEditor(
            ActionEditorContext(
                action: draft,
                isNew: true,
                title: "从模板添加",
                subtitle: "已预填模板「\(template.name)」的内容；请检查名称、要求、快捷键和结果设置后再保存。"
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

    private var transferSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader("导入与导出", hint: "JSON")

            SettingsCard {
                SettingsRow(
                    "导入动作",
                    subtitle: "从 JSON 文件导入。导入后的动作会设为停用，并移除快捷键；确认内容后再逐项启用。"
                ) {
                    Button("导入…") {
                        importActions()
                    }
                    .buttonStyle(KOKSubtleButtonStyle())
                    .help("选择 JSON 文件。导入后的动作一律停用，快捷键会被移除。")
                }

                SettingsRowDivider()

                SettingsRow(
                    "导出动作",
                    subtitle: "包含动作名称与要求，分享前请检查敏感内容。不含快捷键、使用记录和处理过的原文。"
                ) {
                    Button("导出…") {
                        exportActions()
                    }
                    .buttonStyle(KOKSubtleButtonStyle())
                    .help("将动作配置导出为 JSON 文件")
                }
            }
        }
    }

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

                Text(local ? "文字选区 → 本机处理 → 预览结果" : "文字选区 → 当前提问服务 → 预览结果")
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

            SettingsRowDivider()

            SettingsFieldRow("快捷键") {
                ActionShortcutPicker(shortcut: $shortcut)
            }

            if shortcut != nil {
                SettingsNote(local ? "按下快捷键后直接在本机处理已核实的选中文字。" : "按下快捷键时，已核实的选中文字和动作要求会直接发给当前提问服务。只想手动确认？请清除快捷键，改用动作菜单。")
                    .padding(.horizontal, 12).padding(.bottom, 10)
            }

            SettingsRowDivider()

            SettingsToggleRow(
                "启用动作",
                subtitle: "保存后可从动作菜单使用，并响应绑定的快捷键。",
                isOn: $isEnabled
            )

            SettingsRowDivider()

            SettingsToggleRow(
                "允许替换原文",
                subtitle: "仅在可编辑的原选区显示「替换原处」，由你确认后写回。",
                isOn: $allowsReplacement
            )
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
            .disabled(draft.name.isEmpty || (local ? steps.isEmpty : draft.instruction.isEmpty))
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
        action.localSteps = local ? steps : nil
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

private struct ActionCallout: View {
    private let text: String
    private let title: String?
    private let systemImage: String
    private let tint: Color

    init(
        _ text: String,
        title: String? = nil,
        systemImage: String = "info.circle.fill",
        tint: Color = KOKAccent.strong
    ) {
        self.text = text
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 16)
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                if let title {
                    Text(title)
                        .font(KOKType.caption.weight(.semibold))
                        .foregroundStyle(KOKColor.ink)
                }

                Text(text)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            tint.opacity(0.10),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tint.opacity(0.26), lineWidth: 1)
        )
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
private func availableActionName(_ requested: String) -> String {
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
