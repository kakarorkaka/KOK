import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ActionLabel: View {
    let title: String
    let subtitle: String
    let icon: String
    private var accent: Color {
        switch icon {
        case "mic", "waveform", "checklist", "text.viewfinder", "qrcode.viewfinder": return Color(nsColor: .systemTeal)
        case "character.book.closed", "book", "speaker.wave.2", "link", "qrcode": return Color(nsColor: .systemIndigo)
        case "viewfinder", "square.stack.3d.up", "list.bullet": return KOKColor.warning
        default: return KOKAccent.strong
        }
    }
    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium))
                .foregroundStyle(accent).frame(width: 37, height: 37)
                .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(KOKColor.ink).lineLimit(1)
                Text(subtitle).font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

struct ActionIdea: Identifiable {
    enum Content { case voice(VoiceActionPlan), action(KoKAction) }
    let name: String
    let description: String
    let icon: String
    let content: Content
    var shared = false
    var id: String {
        if case .action(let action) = content { return action.id.uuidString }
        return "voice-" + name
    }
    init(_ name: String, _ description: String, _ icon: String, _ plan: VoiceActionPlan) {
        self.name = name; self.description = description; self.icon = icon; content = .voice(plan)
    }
    init(_ action: KoKAction, description: String? = nil, shared: Bool = false) {
        name = action.name
        self.description = description ?? action.recipe
        switch action.name {
        case "英文邮件回复": icon = "arrowshape.turn.up.left"
        case "学英文短语": icon = "book"
        default: icon = action.symbol
        }
        content = .action(action)
        self.shared = shared
    }
    static let todo = ActionIdea("口述待办", "把随口说的几件事整理成待办清单", "checklist", .init(steps: [.speech, .todo]))
    static let english = ActionIdea("说中文，输入英文", "按住说中文，松开后在光标处输入英文", "mic", .init(delivery: .insert))
    static let tidy = ActionIdea(.local([.removeEmptyLines, .uniqueLines, .numbered], name: "清单去重编号"), description: "去掉空行和重复项，再按原顺序编号")
    static let reply = ActionIdea(KoKAction(name: "英文邮件回复", instruction: "根据选中的邮件，用自然、简洁的英文起草一封回复。不要编造承诺、时间或个人信息。只输出正文。"), description: "选中邮件，拟一段简短的英文回复")
    enum Category: String, CaseIterable {
        case image = "图片", link = "链接", text = "文本"
    }

    var category: Category {
        if case .action(let action) = content, let tool = action.tool {
            return tool.needsImage ? .image : .link
        }
        return .text
    }

    var source: String {
        if shared { return "社区分享" }
        if case .action(let action) = content, action.isLocal { return "本机" }
        return "AI"
    }

    func matches(_ query: String) -> Bool {
        var fields = [name, description, category.rawValue, source]
        if category == .link { fields += ["网址", "URL"] }
        if category == .text { fields.append("文字") }
        if case .action(let action) = content {
            if action.tool == .readText { fields.append("OCR") }
            if action.tool == .readQR || action.tool == .makeQR { fields.append("QR") }
        }
        if Category.allCases.contains(where: { $0.rawValue == query }) { return category.rawValue == query }
        if query == "网址" || query == "URL" { return category == .link }
        return PersonalSearch.matches(query: query, fields: fields)
    }

    static let catalog: [ActionIdea] = [
        ActionIdea(.local(.readText)), ActionIdea(.local(.readQR)),
        ActionIdea(.local(.cleanLink)), ActionIdea(.local(.makeQR)),
        ActionIdea(ActionStore.summaryTemplate, description: "把长文整理成要点，保留关键数字、结论和待办"),
        tidy
    ]

    static func usesVoice(_ query: String) -> Bool {
        ["口述", "我说", "说中文", "说话", "语音", "听写", "录音", "按住说", "麦克风"].contains { query.contains($0) }
    }
    static func textDraft(_ query: String) -> KoKAction {
        if let steps = ActionTextStep.suggest(query) { return .local(steps, name: String(steps.map(\.title).joined(separator: "、").prefix(32))) }
        return KoKAction(name: String(query.prefix(20)), instruction: query)
    }
}

struct ActionDiscoveryPage: View {
    @ObservedObject private var store = ActionStore.shared
    @ObservedObject private var voices = VoiceActionStore.shared
    @ObservedObject private var engines = EngineManager.shared
    @State private var query = ""
    @State private var search = ""
    @State private var scope = 0
    @State private var creating = false
    @State private var chosen: ActionIdea?
    @State private var shared: [ActionIdea] = []
    @State private var issue: String?
    @State private var work: Task<Void, Never>?
    @FocusState private var focused: Bool

    private var clean: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var asksForVoice: Bool { ActionIdea.usesVoice(clean) }
    private var filtered: [ActionIdea] {
        let ideas = (scope == 2 ? [] : ActionIdea.catalog) + (scope == 1 ? [] : shared)
        return ideas.filter { $0.matches(search) }
    }

    var body: some View {
        SettingsPage(creating ? "创建动作" : "发现") {
            VStack(alignment: .leading, spacing: 0) {
                if creating { composer } else { directory }
            }.padding(.horizontal, KOKSettings.rowPaddingH).padding(.top, 15)
        }
        .sheet(item: $chosen) { item in
            switch item.content {
            case .voice(let plan):
                VoiceActionCreator(initial: plan, suggestedName: voiceName(item.name), onSaved: { saved() })
            case .action(let action):
                if let tool = action.tool {
                    ActionToolTrial(action: action, tool: tool, shared: item.shared, saved: installed(item) ? nil : { saved(action) })
                } else {
                    DiscoverTextPreview(action: action, shared: item.shared, saved: { saved(action) })
                }
            }
        }
        .onDisappear { stop() }
        .onChange(of: VoiceActionBinding.serviceID(engines.selectedChatEngine)) { _, _ in
            if work != nil { stop(); issue = "服务已变化，请重新生成。" }
        }
    }

    private var directory: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Picker("来源", selection: $scope) {
                    Text("全部").tag(0); Text("KoK 官方").tag(1); Text("社区").tag(2)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 215)
                Spacer()
                TextField("搜索动作", text: $search).textFieldStyle(.roundedBorder).frame(width: 157)
                Button { creating = true; issue = nil } label: { Label("创建动作", systemImage: "plus") }
                    .buttonStyle(KOKPrimaryButtonStyle(height: 30))
            }
            if scope == 2 {
                HStack {
                    Text("打开别人分享的 KoK 动作文件，试用后再添加。").font(KOKType.control).foregroundStyle(KOKColor.inkSecondary)
                    Spacer()
                    Button("打开分享文件…") { browseShared() }
                }.padding(.vertical, 8)
            }
            if let issue { Text(issue).font(KOKType.caption).foregroundStyle(KOKColor.danger) }
            let results = filtered
            VStack(alignment: .leading, spacing: 0) {
                ForEach(ActionIdea.Category.allCases, id: \.self) { category in
                    let items = results.filter { $0.category == category }
                    if !items.isEmpty {
                        HStack(spacing: 12) {
                            Text(category.rawValue).font(KOKType.control).foregroundStyle(KOKColor.inkSecondary)
                                .accessibilityAddTraits(.isHeader)
                            Rectangle().fill(KOKColor.hairline).frame(height: 1)
                        }.frame(height: 30)
                        ForEach(items) { item in
                            HStack(spacing: 14) {
                                Button { chosen = item } label: {
                                    ActionLabel(title: item.name, subtitle: item.description, icon: item.icon)
                                }.buttonStyle(.plain)
                                Text(item.source).font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
                                Button("试用") { chosen = item }.buttonStyle(KOKLinkButtonStyle())
                                if installed(item) {
                                    Button("已添加") { SettingsRouter.shared.task = .actions }.buttonStyle(KOKLinkButtonStyle()).frame(width: 64)
                                } else {
                                    Button("添加") { add(item) }.buttonStyle(KOKSubtleButtonStyle()).frame(width: 64)
                                }
                            }.frame(minHeight: 61)
                        }
                    }
                }
                if results.isEmpty && (scope != 2 || !shared.isEmpty) {
                    Text("没有匹配的动作。").foregroundStyle(.secondary).padding(.vertical, 24)
                }
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 15) {
            Button { stop(); creating = false; issue = nil } label: {
                Label("返回发现", systemImage: "chevron.left")
            }.buttonStyle(KOKLinkButtonStyle())
            Text("你想让 KoK 做什么？").font(.headline)
            HStack {
                TextField("比如，把我说的话整理成待办清单", text: $query, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.plain).focused($focused)
                    .onChange(of: query) { _, _ in issue = nil }.disabled(work != nil)
                if work != nil { ProgressView().controlSize(.small); Button("停止") { stop() } }
                else {
                    Button(asksForVoice ? "生成语音动作" : "预览效果") { generate() }
                        .buttonStyle(KOKPrimaryButtonStyle(height: 32)).disabled(clean.isEmpty)
                }
            }.padding(10).background(KOKColor.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(KOKColor.hairline))
            Text(asksForVoice ? "生成时会把需求发给「\(engines.selectedChatEngine?.name ?? "未选择提问服务")」，可能消耗额度。下方示例可直接打开。"
                 : "支持处理选中文字或口述内容。先看效果，快捷键可以稍后设置。")
                .font(KOKType.control).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let issue { Text(issue).foregroundStyle(KOKColor.danger) }
            Text("从例子开始").font(.headline).padding(.top, 8)
            ForEach([ActionIdea.todo, .english, .tidy, .reply]) { idea in
                Button { chosen = idea } label: {
                    HStack {
                        ActionLabel(title: idea.name, subtitle: idea.description, icon: idea.icon)
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain).disabled(work != nil)
            }
        }.onAppear { focused = true }
    }

    private func generate() {
        guard work == nil, !clean.isEmpty else { return }
        issue = nil
        let request = clean
        if let idea = ActionIdea.catalog.first(where: { $0.name == request }) {
            chosen = idea
            return
        }
        if ["截图", "框选屏幕", "自动点击", "打开应用", "发送邮件"].contains(where: request.contains) {
            issue = "图片识别请到「发现 → 图片」选择动作。自定义支持选中文字和语音，暂不支持自动操作其他应用。"
            return
        }
        guard asksForVoice else {
            let action = ActionIdea.textDraft(request)
            do { try ActionStore.validate(action); chosen = ActionIdea(action) } catch { issue = error.localizedDescription }
            return
        }
        let config = engines.selectedChatEngine
        work = Task { @MainActor in
            defer { if !Task.isCancelled { work = nil } }
            do {
                let plan = try await VoiceActionRuntime().build(request, config: config)
                try Task.checkCancellation()
                chosen = ActionIdea(plan.name, plan.summary, "mic", plan)
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
    private func stop() { work?.cancel(); work = nil }
    private func saved(_ action: KoKAction? = nil) {
        if case .voice = chosen?.content {
            SettingsRouter.shared.actionNotice = "语音动作已保存。设置快捷键后，按住说话即可使用。"
        } else if chosen?.shared == true {
            SettingsRouter.shared.actionNotice = "已保存分享动作，请核对后手动启用。"
        } else if let tool = action?.tool {
            SettingsRouter.shared.actionNotice = "已添加「\(tool.name)」。" + tool.guide + " 可从「动作菜单」运行。"
        } else {
            SettingsRouter.shared.actionNotice = "已保存文字动作。选中文字后，从菜单栏的「动作菜单」运行。"
        }
        chosen = nil
        SettingsRouter.shared.task = .actions
    }
    private func installed(_ item: ActionIdea) -> Bool {
        switch item.content {
        case .voice(let plan): return voices.items.contains { $0.plan == plan }
        case .action(let action):
            return store.actions.contains {
                $0.tool == action.tool && $0.localSteps == action.localSteps && $0.instruction == action.instruction
            }
        }
    }
    private func voiceName(_ name: String) -> String {
        var value = name, i = 1
        while voices.items.contains(where: { $0.name == value }) { i += 1; value = name + "（\(i)）" }
        return value
    }
    private func add(_ idea: ActionIdea) {
        guard !idea.shared, case .action(var action) = idea.content else { chosen = idea; return }
        action.id = UUID()
        action.name = availableActionName(action.name)
        do { try store.save(action); saved(action) } catch { issue = error.localizedDescription }
    }
    private func browseShared() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = "预览动作"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: 5 * 1024 * 1024 + 1) ?? Data()
                shared = try store.previewImport(data).map { ActionIdea($0, shared: true) }
                search = ""
                issue = shared.isEmpty ? "文件中没有动作。" : nil
            } catch { issue = error.localizedDescription }
        }
    }
}

private struct DiscoverTextPreview: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var engines = EngineManager.shared
    @StateObject private var run = ActionRun()
    @State private var draft: KoKAction
    @State private var sample: String
    @State private var problem: String?
    let shared: Bool
    let saved: () -> Void

    init(action: KoKAction, shared: Bool, saved: @escaping () -> Void) {
        var next = action
        next.id = UUID()
        next.name = availableActionName(action.name)
        _draft = State(initialValue: next)
        let message = action.instruction == ActionStore.summaryTemplate.instruction
            ? "设计评审定在周五上午十点。首轮邀请 20 位用户体验，大家一致决定先优化设置页。小林周三前整理反馈，周四发出新版。"
            : "Could we move our Friday meeting to Monday morning?"
        _sample = State(initialValue: action.isLocal ? "确认设计稿\n\n整理素材\n确认设计稿\n发出邀请" : message)
        self.shared = shared
        self.saved = saved
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("试用文字动作").font(KOKType.title)
            if draft.isLocal {
                Text(draft.recipe).foregroundStyle(KOKAccent.strong)
            } else {
                TextField("想怎样处理选中的文字？", text: $draft.instruction, axis: .vertical)
                    .lineLimit(2...4).textFieldStyle(.roundedBorder).disabled(run.busy)
                    .onChange(of: draft.instruction) { _, _ in run.reset() }
            }
            Text("选中文字示例").font(.headline)
            TextEditor(text: $sample).font(KOKType.body).padding(7).frame(height: 90).scrollContentBackground(.hidden)
                .background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9))
                .accessibilityLabel("测试原文").disabled(run.busy).onChange(of: sample) { _, _ in run.reset() }
            HStack {
                Text(draft.isLocal ? "本机处理，不联网、不替换原文。" : "试运行会将原文和要求发给「\(engines.selectedChatEngine?.name ?? "未选择提问服务")」，可能消耗额度。")
                    .font(KOKType.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if run.busy { Button("停止") { run.stop() } }
                else { Button("试运行") { trial() } }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    if case .failed(let reason) = run.phase { Text(reason).foregroundStyle(KOKColor.danger) }
                    if case .stopped = run.phase { Text("已停止").foregroundStyle(.secondary) }
                    if !run.output.isEmpty { Text(run.output).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    else if run.phase == .idle { Text("试运行后在这里查看结果").foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(12).background(KOKAccent.base.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Text("动作名称")
                TextField("名称", text: $draft.name).textFieldStyle(.roundedBorder)
                if !shared { ActionShortcutPicker(shortcut: $draft.shortcut) }
            }
            if shared { Text("分享动作将以停用状态保存，请核对内容后再启用。").font(KOKType.caption) }
            HStack {
                if let problem { Text(problem).font(KOKType.caption).foregroundStyle(KOKColor.danger) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("存为新动作") {
                    do {
                        try ActionHotKeys.shared.check(draft.shortcut, excluding: draft.id)
                        try ActionStore.shared.save(draft)
                        saved()
                    } catch { problem = error.localizedDescription }
                }.buttonStyle(KOKPrimaryButtonStyle(height: 30)).disabled(run.busy)
            }
        }.padding(22).frame(width: 560, height: 535)
        .onAppear { if draft.isLocal { trial() } }
        .onDisappear { run.reset() }
        .onChange(of: VoiceActionBinding.serviceID(engines.selectedChatEngine)) { _, _ in run.reset() }
    }
    private func trial() {
        run.run(action: draft, text: sample, config: draft.isLocal ? nil : engines.selectedChatEngine)
    }
}
