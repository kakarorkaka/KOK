import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ActionLabel: View {
    let title: String
    let subtitle: String
    let icon: String
    private var accent: Color {
        switch icon {
        case "mic", "waveform": return KOKColor.danger
        case "text.bubble", "wand.and.stars": return KOKAccent.strong
        default: return KOKColor.inkSecondary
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
        case featured = "精选 AI 动作", image = "图片", link = "链接", text = "文本"
    }

    var category: Category {
        if case .action(let action) = content, action.guidance != nil, !shared { return .featured }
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
        if category == .featured { fields += ["参考图", "图片", "看图"] }
        if category == .link { fields += ["网址", "URL"] }
        if category == .text { fields.append("文字") }
        if case .action(let action) = content {
            if action.tool == .readText { fields.append("OCR") }
            if action.tool == .readQR || action.tool == .makeQR { fields.append("QR") }
        }
        if query == "图片" { return category == .image || category == .featured }
        if Category.allCases.contains(where: { $0.rawValue == query }) { return category.rawValue == query }
        if query == "网址" || query == "URL" { return category == .link }
        return PersonalSearch.matches(query: query, fields: fields)
    }

    static let catalog: [ActionIdea] = GuidedAction.featured.map { ActionIdea($0.template, description: $0.summary) } + [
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
    @ObservedObject private var voice = VoiceShortcutManager.shared
    @AppStorage("voice_typing_fn_mode") private var mode = VoiceTypingController.FnMode.smart.rawValue
    @ObservedObject private var keys = HotKeyManager.shared
    @ObservedObject private var store = ActionStore.shared
    @ObservedObject private var voices = VoiceActionStore.shared
    @ObservedObject private var engines = EngineManager.shared
    @State private var query = ""
    @State private var search = ""
    @State private var scope = 0
    @ObservedObject private var router = SettingsRouter.shared
    @State private var creating = false
    @State private var fromActions = false
    @State private var chosen: ActionIdea?
    @State private var shared: [ActionIdea] = []
    @State private var issue: String?
    @State private var work: Task<Void, Never>?
    @FocusState private var focused: Bool

    private var clean: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var asksForVoice: Bool { ActionIdea.usesVoice(clean) }
    private var showReading: Bool {
        scope != 2 && PersonalSearch.matches(query: search, fields: ["朗读选中文字", "文本", "本机", "系统语音"])
    }
    private var filtered: [ActionIdea] {
        let ideas = (scope == 2 ? [] : ActionIdea.catalog) + (scope == 1 ? [] : shared)
        return ideas.filter { $0.matches(search) }
    }

    var body: some View {
        SettingsPage(creating ? "创建动作" : "发现") {
            VStack(alignment: .leading, spacing: 0) {
                if creating { composer } else { directory }
            }.padding(.top, 12)
        }
        .onAppear {
            if let query = router.discoveryQuery {
                search = query
                router.discoveryQuery = nil
            }
        }
        .onChange(of: router.createAction, initial: true) { _, requested in
            guard requested else { return }
            router.createAction = false
            fromActions = true
            creating = true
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
            if scope != 2 && search.isEmpty {
                HStack(spacing: 10) {
                    if VoiceTypingController.FnMode.resolve(mode, for: voice.shortcut) == .smart {
                        KOKShortcutKeys(shortcut: "Fn")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("点按听写，按住问 AI").font(KOKType.label.weight(.semibold))
                            Text("划词或指向图片，按住 Fn 说出要求。" + (keys.questionKeyLabel.map { "打字用 \($0)。" } ?? ""))
                                .font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
                        }.fixedSize(horizontal: false, vertical: true)
                    } else {
                        Image(systemName: "text.viewfinder").foregroundStyle(KOKAccent.strong)
                        Text(keys.questionKeyLabel.map { "划词、复制图片或悬停在图上，点按 \($0) 打字，按住说话。" }
                             ?? "在「我的动作」设置选中提问快捷键，或打开面板添加图片。")
                            .font(KOKType.control).foregroundStyle(KOKColor.inkSecondary)
                    }
                    Spacer(minLength: 4)
                    Button("打开面板") { ActionPanelController.shared.showEmpty() }
                        .buttonStyle(KOKLinkButtonStyle())
                }.padding(.horizontal, 12).padding(.vertical, 10)
                    .background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10))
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
                    let includeReading = category == .text && showReading
                    if !items.isEmpty || includeReading {
                        HStack(spacing: 12) {
                            Text(category.rawValue).font(KOKType.control).foregroundStyle(KOKColor.inkSecondary)
                                .accessibilityAddTraits(.isHeader)
                            Rectangle().fill(KOKColor.hairline).frame(height: 1)
                        }.frame(height: 30)
                        SettingsCard {
                          ForEach(items) { item in
                            if item.id != items.first?.id { SettingsRowDivider() }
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
                            }.padding(.horizontal, 14).frame(minHeight: 61)
                          }
                          if includeReading {
                              if !items.isEmpty { SettingsRowDivider() }
                              OptionalShortcutRow(action: .speak)
                          }
                        }.padding(.bottom, 10)
                    }
                }
                if results.isEmpty && !showReading && (scope != 2 || !shared.isEmpty) {
                    Text("没有匹配的动作。").foregroundStyle(.secondary).padding(.vertical, 24)
                }
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 15) {
            Button {
                stop()
                creating = false
                issue = nil
                if fromActions { router.task = .actions }
            } label: {
                Label(fromActions ? "返回我的动作" : "返回发现", systemImage: "chevron.left")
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
                 : "可处理文字、口述内容和参考图。先看效果，再决定是否绑定快捷键。")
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
        if ["自动点击", "打开应用", "发送邮件"].contains(where: request.contains) {
            issue = "可以添加参考图和文字，暂不支持自动操作其他应用。"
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
        } else if let guidance = action?.guidance {
            SettingsRouter.shared.actionNotice = guidance == .screenshot
                ? "已恢复旧版截图动作。设置快捷键可直接框选。"
                : "已添加「\(action?.name ?? guidance.title)」。从动作菜单选择，补充要求后运行。"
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
                $0.tool == action.tool && $0.localSteps == action.localSteps && $0.instruction == action.instruction && $0.guidance == action.guidance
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

struct DiscoverTextPreview: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var engines = EngineManager.shared
    @StateObject private var run = ActionRun()
    @State private var draft: KoKAction
    @ObservedObject private var speech = ActionPanelController.trialSpeech
    @State private var reference: ActionReference?
    private let originalSample: String
    @State private var ocr = false
    @State private var copied = false
    @State private var intent = ""
    @State private var sample: String
    @State private var problem: String?
    let shared: Bool
    let saved: (() -> Void)?

    init(action: KoKAction, shared: Bool, saved: (() -> Void)? = nil) {
        var next = action
        next.id = UUID()
        if saved != nil { next.name = availableActionName(action.name) }
        _draft = State(initialValue: next)
        let message = action.instruction == ActionStore.summaryTemplate.instruction
            ? "设计评审定在周五上午十点。首轮邀请 20 位用户体验，大家一致决定先优化设置页。小林周三前整理反馈，周四发出新版。"
            : "Could we move our Friday meeting to Monday morning?"
        let example = action.guidance?.example ?? (action.isLocal ? "确认设计稿\n\n整理素材\n确认设计稿\n发出邀请" : message)
        originalSample = example
        _sample = State(initialValue: example)
        self.shared = shared
        self.saved = saved
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                ActionLabel(title: draft.name, subtitle: draft.guidance?.summary ?? "更换示例，试试自己的内容", icon: draft.symbol)
                if saved == nil { Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
            if draft.isLocal {
                Text(draft.recipe).foregroundStyle(KOKAccent.strong)
            } else {
                if shared {
                    TextField("核对分享动作的要求", text: $draft.instruction, axis: .vertical)
                        .lineLimit(2...3).textFieldStyle(.roundedBorder).disabled(run.busy)
                        .onChange(of: draft.instruction) { _, _ in run.reset() }
                } else if saved != nil {
                    DisclosureGroup("编辑动作要求") {
                        TextField("想怎样处理材料？", text: $draft.instruction, axis: .vertical)
                            .lineLimit(2...3).textFieldStyle(.roundedBorder).disabled(run.busy)
                            .onChange(of: draft.instruction) { _, _ in run.reset() }
                    }
                }
                ActionReferencePicker(reference: $reference, recognize: {
                    guard let reference else { return }
                    ocr = true
                    copied = false
                    run.run(action: .local(.readText), text: "", config: nil, reference: reference)
                })
                    .disabled(run.busy || speech.active)
                    .onChange(of: reference) { _, new in
                        if new != nil && sample == originalSample { sample = "" }
                        run.reset()
                    }
            }
            if draft.guidance != .screenshot {
                TextField("输入或粘贴原文", text: $sample, axis: .vertical)
                    .lineLimit(2...3).textFieldStyle(.plain).font(KOKType.body).padding(10)
                    .background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityLabel("测试原文").disabled(run.busy).onChange(of: sample) { _, _ in run.reset() }
            }
            if !draft.isLocal {
                HStack {
                    TextField(draft.guidance?.placeholder ?? "本次补充要求（可选）", text: $intent, axis: .vertical)
                        .lineLimit(1...3).textFieldStyle(.roundedBorder).disabled(run.busy || speech.active)
                        .onChange(of: intent) { _, _ in run.reset() }
                    if speech.active {
                        if speech.phase == .listening { Button("结束口述") { speech.finish() } }
                        else { ProgressView().controlSize(.small) }
                        Button("取消口述") { speech.cancel() }
                    } else {
                        Menu {
                            Text(VoiceRecognitionSettings.backend.sendsAudioToCloud ? "录音将发给腾讯云识别" : "使用系统语音识别")
                            if draft.guidance != .screenshot { Button("说出原文") { dictate(.source) } }
                            Button("说出本次要求") { dictate(.instruction) }
                        } label: { Image(systemName: "mic") }
                            .menuStyle(.borderlessButton).fixedSize().disabled(run.busy).accessibilityLabel("口述输入")
                    }
                }
            }
            HStack {
                Text(disclosure)
                    .font(KOKType.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if run.busy { Button("停止") { run.stop() } }
                else {
                    Button(reference == nil ? "试运行" : "发送参考图") { trial() }
                        .buttonStyle(KOKPrimaryButtonStyle(height: 30))
                        .disabled(speech.active || (reference == nil && (draft.guidance == .screenshot || sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)))
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    if run.complete {
                        HStack {
                            Text(ocr ? "本机识别 · 未发送图片" : "处理结果").font(KOKType.caption).foregroundStyle(.secondary)
                            Spacer()
                            if ocr && draft.guidance != .screenshot {
                                Button("仅用文字") {
                                    sample = run.output
                                    reference = nil
                                    run.reset()
                                }.buttonStyle(KOKLinkButtonStyle())
                            }
                            Button(copied ? "已复制" : "复制结果") { copied = run.copyOutput() }.buttonStyle(KOKLinkButtonStyle())
                        }
                    }
                    if case .failed(let reason) = run.phase { Text(reason).foregroundStyle(KOKColor.danger) }
                    if case .stopped = run.phase { Text("已停止").foregroundStyle(.secondary) }
                    if !run.output.isEmpty { Text(run.output).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    else if run.phase == .idle { Text("试运行后在这里查看结果").foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(12).background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10))
            if let problem { Text(problem).font(KOKType.caption).foregroundStyle(KOKColor.danger) }
            if let saved {
                HStack {
                    Text("动作名称")
                    TextField("名称", text: $draft.name).textFieldStyle(.roundedBorder)
                    if !shared { ActionShortcutPicker(shortcut: $draft.shortcut) }
                }
                if shared { Text("分享动作将以停用状态保存，请核对内容后再启用。").font(KOKType.caption) }
                HStack {
                    Spacer()
                    Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("存为新动作") {
                        do {
                            try ActionHotKeys.shared.check(draft.shortcut, excluding: draft.id)
                            try ActionStore.shared.save(draft)
                            saved()
                        } catch { problem = error.localizedDescription }
                    }.buttonStyle(KOKPrimaryButtonStyle(height: 30)).disabled(run.busy || speech.active)
                }
            }
        }.padding(22).frame(width: 560, height: saved == nil ? 460 : 565)
        .onAppear { if draft.isLocal { trial() } }
        .onDisappear { speech.cancel(); run.reset() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if speech.phase == .listening && !speech.canListen() { speech.cancel() }
        }
        .onChange(of: VoiceActionBinding.serviceID(engines.selectedChatEngine)) { _, _ in run.reset() }
    }
    private var disclosure: String {
        if draft.isLocal { return "本机处理，不联网、不替换原文。" }
        let service = engines.selectedChatEngine?.name ?? "未选择提问服务"
        if reference != nil { return "参考图和文字将发给「\(service)」。需支持看图，可能消耗额度。" }
        if draft.guidance == .screenshot { return "先添加参考图。看图需使用支持图片的提问模型。" }
        return "文字和要求将发给「\(service)」，可能消耗额度。"
    }

    private func dictate(_ destination: ActionSpeech.Destination) {
        guard !VoiceTypingController.shared.isActive, !ActionPanelController.shared.recordingSpeech,
              !ChatPanelController.shared.hasPendingChatPress, !ChatPanelController.shared.viewModel.isListening,
              !ChatPanelController.shared.viewModel.isTranscribing, !ScreenshotCapture.isActive,
              !LongScreenshotController.shared.isActive else {
            problem = "请先结束正在进行的语音或截图。"
            return
        }
        problem = nil
        let window = NSApp.keyWindow
        speech.canListen = { [weak window] in window?.isKeyWindow == true }
        speech.start(destination) { destination, text, warning in
            problem = warning
            guard !text.isEmpty else { return }
            if destination == .source {
                sample = ChatPanelController.appendingDictation(text, to: sample == originalSample ? "" : sample)
            } else {
                intent = ChatPanelController.appendingDictation(text, to: intent)
            }
        }
    }
    private func trial() {
        copied = false
        ocr = false
        run.run(action: draft, text: sample, config: draft.isLocal ? nil : engines.selectedChatEngine, reference: reference, intent: intent)
    }
}
