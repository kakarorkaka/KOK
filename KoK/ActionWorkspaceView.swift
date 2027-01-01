import SwiftUI

struct ActionWorkspaceView: View {
    @ObservedObject private var model: ActionWorkspace
    @ObservedObject private var run: ActionRun
    @ObservedObject private var store: ActionStore
    @ObservedObject private var speech: ActionSpeech
    @ObservedObject private var engines = EngineManager.shared
    @FocusState private var focus: Field?
    @State private var hoveredAction: UUID?
    private enum Field { case text, search, intent, question }
    let close: () -> Void
    let settings: (KoKAction?) -> Void
    let replace: () -> Void
    let resize: (CGFloat?) -> Void

    init(model: ActionWorkspace, close: @escaping () -> Void, settings: @escaping (KoKAction?) -> Void,
         replace: @escaping () -> Void, resize: @escaping (CGFloat?) -> Void = { _ in }) {
        self.model = model; run = model.run; store = model.store; speech = model.speech
        self.close = close; self.settings = settings; self.replace = replace; self.resize = resize
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if model.chosen != nil || model.asking {
                    Button { model.back() } label: { Image(systemName: "chevron.left").frame(width: 24, height: 26) }
                        .help("返回动作菜单").accessibilityLabel("返回动作菜单")
                }
                Text(model.chosen?.name ?? (model.asking ? "回答" : "KoK")).font(KOKType.title).lineLimit(1)
                Spacer()
                if model.chosen?.tool == nil && run.phase == .idle && !speech.active && (model.input.origin == nil || model.chosen == nil || canAddIntent) { speechMenu }
                Button { settings(nil) } label: { Image(systemName: "slider.horizontal.3").frame(width: 26, height: 26) }
                    .help("管理动作").accessibilityLabel("管理动作")
                Button(action: close) { Image(systemName: "xmark").frame(width: 26, height: 26) }
                    .help("关闭（Esc）").accessibilityLabel("关闭")
            }
            .buttonStyle(IconButtonStyle())
            if model.chosen?.isLocal != true && run.phase == .idle && !speech.active {
                if model.chosen == nil { contextText }
                ActionReferencePicker(reference: $model.input.reference, recognize: {
                    model.back()
                    model.execute(.local(.readText), adHoc: true)
                })
                .onChange(of: model.input.reference) { _, item in
                    if item != nil { model.notice = nil }
                    focusInput()
                }
            }
            if let action = model.chosen, action.tool?.needsImage == true {
                ActionImagePicker(image: run.imageInput) { source in
                    model.execute(action, image: source)
                }.frame(height: 86).disabled(run.busy)
            } else if model.chosen == nil {
                EmptyView()
            } else if (run.phase == .idle && model.input.origin == nil &&
                       (!model.input.text.isEmpty || (model.input.reference == nil && model.chosen?.guidance != .screenshot))) || model.chosen?.tool != nil {
                TextField(model.chosen?.tool == nil ? "输入或粘贴要处理的文字" : "粘贴一个网址", text: Binding(get: { model.input.text }, set: {
                    guard $0 != model.input.text else { return }
                    if model.chosen?.tool != nil { run.reset(); model.copied = false }
                    model.setText($0)
                }), axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(2...5).font(KOKType.body)
                    .padding(10).background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10))
                    .focused($focus, equals: .text).accessibilityLabel("要处理的文字")
                    .disabled(speech.active)
            } else if !model.input.text.isEmpty {
                ScrollView {
                    Text(verbatim: model.input.text).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 53).foregroundStyle(KOKColor.inkSecondary).font(KOKType.body)
            }
            if let notice = model.notice {
                Text(notice).font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if speech.active {
                speechControls
            } else if model.asking {
                answer
            } else if let action = model.chosen {
                result(action)
            } else { chooser }
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(KOKColor.ink).background(KOKChatPanelBackground(cornerRadius: KOKRadius.window))
        .clipShape(RoundedRectangle(cornerRadius: KOKRadius.window, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: KOKRadius.window, style: .continuous).strokeBorder(KOKColor.hairline))
        .tint(KOKAccent.base)
        .onAppear { focusInput() }
        .onChange(of: model.focusToken) { _, _ in focusInput() }
        .onChange(of: model.searching) { _, _ in focusInput() }
        .onChange(of: focus) { _, value in
            model.searchFocused = value == .search
            model.questionFocused = value == .question
        }
        .onChange(of: run.phase) { _, phase in if phase != .complete { resize(nil) } }
        .onDisappear { speech.cancel() }
    }

    private var canAddIntent: Bool {
        model.chosen?.isLocal == false
    }

    private var speechMenu: some View {
        Menu {
            Text(VoiceRecognitionSettings.backend.sendsAudioToCloud ? "录音将发给腾讯云识别" : "使用系统语音识别")
            Text("最多 60 秒，转写后不会自动运行")
            if model.input.origin == nil && model.chosen?.guidance != .screenshot {
                Button(model.input.text.isEmpty ? "说出原文" : "追加口述文字") { dictate(.source) }
            }
            if canAddIntent { Button("说出本次要求") { dictate(.instruction) } }
            if model.chosen == nil { Button("说出问题或要求") { dictate(.instruction) } }
        } label: {
            Image(systemName: "mic").frame(width: 26, height: 26)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("用语音输入文字或要求").accessibilityLabel("语音输入")
    }

    private func dictate(_ destination: ActionSpeech.Destination) {
        guard !ActionPanelController.trialSpeech.active, !VoiceTypingController.shared.isActive, !ChatPanelController.shared.hasPendingChatPress,
              !ChatPanelController.shared.viewModel.isListening,
              !ChatPanelController.shared.viewModel.isTranscribing, !ScreenshotCapture.isActive,
              !LongScreenshotController.shared.isActive else { model.notice = "请先结束正在进行的语音或截图。"; return }
        model.notice = nil
        speech.start(destination) { destination, text, warning in
            if !text.isEmpty {
                if destination == .instruction && canAddIntent {
                    model.intent = ChatPanelController.appendingDictation(text, to: model.intent)
                    focus = .intent
                } else if destination == .instruction {
                    model.searching = false
                    model.query = ""
                    model.question = ChatPanelController.appendingDictation(text, to: model.question)
                    focus = .question
                } else {
                    model.setText(ChatPanelController.appendingDictation(text, to: model.input.text))
                }
            }
            model.notice = warning ?? "已转写，请核对后再运行。"
        }
    }

    private var speechControls: some View {
        VStack(spacing: 14) {
            Spacer()
            if speech.phase == .listening {
                Image(systemName: "waveform").foregroundStyle(KOKColor.recording).font(.title2)
                Text("正在听写 · 最长 60 秒")
                Button("结束听写") { speech.finish() }.buttonStyle(KOKPrimaryButtonStyle())
            } else { ProgressView(speech.phase == .preparing ? "准备麦克风…" : "正在转写…") }
            Button("取消") { speech.cancel() }.buttonStyle(KOKLinkButtonStyle())
            Spacer()
        }.frame(maxWidth: .infinity)
    }

    private func focusInput() {
        guard run.phase == .idle else { return }
        if model.chosen == nil {
            focus = model.searching ? .search : .question
        } else if canAddIntent && (model.input.reference != nil || !model.input.text.isEmpty || model.chosen?.guidance == .screenshot) {
            focus = .intent
        } else {
            focus = .text
        }
    }

    private var disclosure: some View {
        let rows = model.choices
        let current = model.chosen ?? (model.searching ? (rows.indices.contains(model.highlight) ? rows[model.highlight] : model.temporary) : nil)
        if model.input.reference != nil && current?.isLocal != true {
            return Text(engines.selectedChatEngine.map { "确认后将参考图和文字发给「\($0.name)」· 需支持看图" } ?? "请先选择支持看图的提问服务")
                .font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary).lineLimit(2)
        }
        if current?.tool?.needsImage == true {
            return Text(model.input.reference == nil ? "本机识别剪贴板图片，也可选文件" : "本机识别参考图，不外发").font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary).lineLimit(2)
        }
        return Text(current?.isLocal == true ? "在本机处理 · 不发送原文" : (engines.selectedChatEngine.map { "原文和要求将发给「\($0.name)」" } ?? "AI 动作需先选择提问服务"))
            .font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary).lineLimit(2)
    }

    @ViewBuilder private var contextText: some View {
        if model.editingText {
            HStack(alignment: .top, spacing: 8) {
                TextField("输入或粘贴参考文字", text: Binding(get: { model.input.text }, set: model.setText), axis: .vertical)
                    .lineLimit(2...4).textFieldStyle(.plain).font(KOKType.body)
                    .focused($focus, equals: .text).accessibilityLabel("参考文字")
                Button("完成") { model.editingText = false; focusInput() }
                    .buttonStyle(KOKLinkButtonStyle())
            }.padding(10).background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10))
        } else if model.hasText {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "text.quote").foregroundStyle(KOKColor.inkSecondary)
                Button {
                    model.editingText = true
                    focus = .text
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("参考文字 · \(model.input.text.count) 字").font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
                        Text(verbatim: model.input.text).font(KOKType.body).lineLimit(2).multilineTextAlignment(.leading)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).help("查看或编辑参考文字")
                Button { model.removeText() } label: {
                    Image(systemName: "xmark").font(KOKType.label).frame(width: 24, height: 24)
                }
                .buttonStyle(IconButtonStyle()).foregroundStyle(KOKColor.inkSecondary)
                .help("移除参考文字").accessibilityLabel("移除参考文字")
            }.padding(10).background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var questionBox: some View {
        VStack(alignment: .leading, spacing: 9) {
            TextField(model.hasContext ? "想问什么，或希望怎么处理？" : "直接提问，或说说你想做什么", text: $model.question, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.plain).font(KOKType.body)
                .focused($focus, equals: .question).accessibilityLabel("自由提问")
                .onSubmit { model.ask() }
            HStack(spacing: 10) {
                if !model.hasText && !model.editingText {
                    Button { model.editingText = true; focus = .text } label: {
                        Label("参考文字", systemImage: "plus")
                    }.buttonStyle(KOKLinkButtonStyle())
                }
                if model.input.reference != nil && model.question.isEmpty {
                    Button("描述这张图") { model.question = "请描述这张图中的主要内容和关键细节。"; focus = .question }
                        .buttonStyle(KOKLinkButtonStyle())
                }
                Spacer(minLength: 2)
                if model.question.count > 4000 {
                    Text("问题最多 4,000 字").foregroundStyle(KOKColor.danger).font(KOKType.caption)
                }
                Button { model.ask() } label: {
                    Label(model.input.reference == nil ? "提问" : "带图提问", systemImage: "arrow.up")
                }.buttonStyle(KOKPrimaryButtonStyle(height: 28)).disabled(!model.canAsk)
            }
        }.padding(11)
            .background(KOKColor.surface, in: RoundedRectangle(cornerRadius: KOKRadius.control))
            .overlay(RoundedRectangle(cornerRadius: KOKRadius.control).strokeBorder(focus == .question ? KOKColor.borderStrong : KOKColor.hairline))
            .kokAnimation(KOKMotion.feedback, value: focus)
    }

    private var answer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: model.question).font(KOKType.body).lineLimit(3).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10))
            ActionOutputView(run: run, formatsAnswer: true)
            HStack {
                if run.busy { Button("停止") { run.stop() }.buttonStyle(KOKSubtleButtonStyle()) }
                else {
                    Button("修改问题") { model.editQuestion() }.buttonStyle(KOKLinkButtonStyle())
                    if run.complete && run.output.count <= SelectionProvider.maxTextLength {
                        Button("仅用结果继续") { model.continueWithResult() }.buttonStyle(KOKLinkButtonStyle())
                    }
                    Spacer()
                    if run.complete {
                        Button(model.copied ? "已复制" : "复制结果") { model.copyResult() }.buttonStyle(KOKPrimaryButtonStyle(height: 30))
                    } else {
                        Button(model.input.reference == nil ? "重试" : "重新发送参考图") { model.ask() }
                    }
                }
            }
        }
    }

    private var chooser: some View {
        let rows = model.choices
        return VStack(alignment: .leading, spacing: 9) {
            if model.searching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(KOKColor.inkMuted)
                    TextField("搜索动作，或写一个临时动作", text: $model.query)
                        .textFieldStyle(.plain).font(KOKType.body).focused($focus, equals: .search)
                        .onSubmit { model.chooseHighlighted() }
                    if !model.query.isEmpty {
                        Button { model.query = ""; focus = .search } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(KOKColor.inkMuted).accessibilityLabel("清空要求")
                    }
                    Button("返回提问") { model.query = ""; model.searching = false }.buttonStyle(KOKLinkButtonStyle())
                }.padding(.horizontal, 10).frame(height: 36)
                    .background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10))
            } else {
                questionBox
                HStack {
                    Text(model.question.isEmpty ? "快捷动作" : "用动作处理").font(KOKType.control).foregroundStyle(KOKColor.inkSecondary)
                    Spacer()
                    Button { model.searching = true } label: { Label("搜索动作", systemImage: "magnifyingglass") }
                        .buttonStyle(KOKLinkButtonStyle())
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, action in
                            choice(action, index: index, temporary: false).id(index)
                        }
                        if let temporary = model.temporary {
                            choice(temporary, index: rows.count, temporary: true).id(rows.count)
                        } else if model.query.count > 4000 {
                            Text("临时要求最多 4,000 字").font(KOKType.caption)
                        } else if rows.isEmpty {
                            Text(model.input.reference == nil ? "写一句要求，或前往设置添加动作。" : "请先提取文字，再使用本机文字动作。")
                                .font(KOKType.body).foregroundStyle(KOKColor.inkSecondary).padding(.vertical, 20)
                            Button("管理动作") { settings(nil) }
                        }
                    }
                }.onChange(of: model.highlight) { _, value in proxy.scrollTo(value) }
                .onChange(of: model.query) { _, _ in proxy.scrollTo(model.highlight, anchor: .top) }
            }
            HStack {
                disclosure
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    if model.searching {
                        KOKKeyCap(text: "↑↓")
                        Text("选择")
                    }
                    KOKKeyCap(text: "↩")
                    Text(model.searching ? "确认" : "提问")
                }
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.inkMuted)
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.searching ? "上下键选择，回车确认" : "回车提问")
            }
        }
    }

    private func choice(_ action: KoKAction, index: Int, temporary: Bool) -> some View {
        let current = model.searching && model.highlight == index
        let hovered = hoveredAction == action.id
        return Button { model.select(action, adHoc: temporary || model.isSuggestion(action)) } label: {
            HStack(spacing: 10) {
                Image(systemName: temporary && !action.isLocal ? "text.cursor" : action.symbol)
                    .font(KOKType.bubble.weight(.medium))
                    .frame(width: 26, height: 26)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .background(KOKColor.surface, in: RoundedRectangle(cornerRadius: KOKRadius.chip))
                    .accessibilityHidden(true)
                Text(temporary ? action.recipe : action.name).lineLimit(1).font(KOKType.body)
                Spacer(minLength: 0)
                Text(action.isLocal ? "本机" : "AI").font(KOKType.caption)
                    .foregroundStyle(action.isLocal ? KOKColor.success : KOKColor.inkMuted)
                if let key = action.shortcut { KOKShortcutKeys(shortcut: key.displayString) }
                if current { Image(systemName: "return").font(KOKType.caption) }
            }
            .padding(.horizontal, 8)
            .frame(height: 37)
            .contentShape(Rectangle())
            .background(current ? KOKColor.pressedFill : (hovered ? KOKColor.hoverFill : Color.clear),
                        in: RoundedRectangle(cornerRadius: KOKRadius.chip))
            .kokAnimation(KOKMotion.feedback, value: hovered)
        }
        .buttonStyle(.plain)
        .help(action.recipe)
        .accessibilityAddTraits(current ? .isSelected : [])
        .onHover { inside in
            if inside {
                hoveredAction = action.id
                model.highlight = index
            } else if hovered {
                hoveredAction = nil
            }
        }
    }

    @ViewBuilder private func result(_ action: KoKAction) -> some View {
        Divider()
        if run.phase == .idle {
            if canAddIntent {
                TextField(action.guidance?.placeholder ?? "本次补充要求（可选）", text: $model.intent, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(2...4).font(KOKType.body)
                    .padding(10).background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10))
                    .focused($focus, equals: .intent).accessibilityLabel("本次要求")
            }
            ScrollView { Text(action.recipe).font(KOKType.control).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
            disclosure
        } else {
            ActionOutputView(run: run, resize: action.tool == nil && model.input.reference == nil ? resize : { _ in })
        }
        HStack {
            if model.isTemporary && action.tool == nil && (run.phase == .idle || model.input.reference == nil) {
                Button {
                    var draft = action
                    draft.name = action.guidance?.title ?? (action.isLocal ? action.recipe.replacingOccurrences(of: " → ", with: " · ") : String(action.instruction.prefix(16)))
                    settings(draft)
                } label: { Label("存为动作", systemImage: "plus") }
                    .buttonStyle(KOKTonalButtonStyle()).disabled(run.busy)
                    .help("只保存处理方法，不带入原文和结果")
            }
            if model.input.reference != nil && !action.isLocal && !run.busy && run.phase != .idle {
                Button("修改提问") { model.revise() }.buttonStyle(KOKLinkButtonStyle())
            }
            if run.complete, run.imageOutput == nil, run.output.count <= SelectionProvider.maxTextLength {
                Button(model.input.reference == nil ? "继续处理" : "仅用结果继续") { model.continueWithResult() }
                    .buttonStyle(KOKLinkButtonStyle()).help("把结果作为下一次输入，不改动原选区")
            }
            Spacer(minLength: 0)
            if run.busy {
                Button("停止") { run.stop() }
            } else if run.complete {
                Button(model.copied ? "已复制" : (run.imageOutput == nil ? "复制" : "复制二维码")) { model.copyResult() }.help("复制结果（⌘C）")
                if model.input.replacement(for: action, complete: true) != nil && store.actions.contains(action) {
                    Button("替换原处", action: replace).buttonStyle(KOKTonalButtonStyle()).help("核对原选区后替换（⌘↩）")
                }
            } else if action.tool?.needsImage != true {
                Button(run.phase == .idle ? (model.input.reference == nil ? "运行" : "发送参考图") : (model.input.reference == nil ? "重试" : "重新发送参考图")) { model.execute(action, adHoc: model.isTemporary) }
                    .buttonStyle(KOKPrimaryButtonStyle(height: 30))
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(model.input.reference == nil && (action.guidance == .screenshot || model.input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }.buttonStyle(KOKSubtleButtonStyle())
    }
}

struct ActionOutputView: View {
    @ObservedObject var run: ActionRun
    var formatsAnswer = false
    var resize: (CGFloat?) -> Void = { _ in }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                if run.busy { ProgressView().controlSize(.small) }
                Text(run.busy ? "处理中 · \(run.serviceName)" : run.serviceName).lineLimit(1)
                if run.phase == .stopped { Text("已停止 · 结果不完整") }
            }.foregroundStyle(KOKColor.inkSecondary).font(KOKType.caption)
            if case .failed(let failure) = run.phase {
                Text(run.output.isEmpty ? failure : "结果不完整。\(failure)")
                    .foregroundStyle(KOKColor.danger).font(KOKType.control).lineLimit(3)
            }
            if let image = run.imageOutput {
                Image(decorative: image, scale: 1).resizable().interpolation(.none).scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("生成的二维码")
            } else {
                ScrollView {
                    Group {
                        if formatsAnswer {
                            MarkdownText(raw: run.output)
                        } else {
                            Text(verbatim: run.output).font(KOKType.body).lineSpacing(5).textSelection(.enabled)
                        }
                    }
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            if run.complete { resize(height + 226) }
                        }
                        .background {
                            if run.complete {
                                GeometryReader { proxy in Color.clear.onAppear { resize(proxy.size.height + 226) } }
                            }
                        }
                }.id(run.serviceName)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct ActionTrialView: View {
    let action: KoKAction
    @StateObject private var run = ActionRun()
    @ObservedObject private var engines = EngineManager.shared
    @State private var example = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        if let tool = action.tool {
            ActionToolTrial(action: action, tool: tool)
        } else if !action.isLocal {
            DiscoverTextPreview(action: action, shared: false)
        } else {
            textTrial
        }
    }
    private var textTrial: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("试运行 · \(action.name)").font(KOKType.title).lineLimit(1)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(action.isLocal ? "本机处理 · 不发送、不保存，也不替换原文。" : "只发送下方文字和动作要求给「\(engines.selectedChatEngine?.name ?? "未选择提问服务")」。可能消耗额度，不保存结果，不替换原文。")
                .font(KOKType.control).foregroundStyle(KOKColor.inkSecondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $example).font(KOKType.body).padding(8).scrollContentBackground(.hidden)
                .frame(height: 104).background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("测试原文").disabled(run.busy).onChange(of: example) { _, _ in run.reset() }
            HStack {
                Button("填入示例") { example = action.isLocal ? "KoK\n\nStudio\nKoK\nApple" : "我们这边就是想问一下，之前说的那份设计稿，这周五之前方便发我一份吗？" }.disabled(run.busy || !example.isEmpty)
                Spacer()
                if run.busy { Button("停止") { run.stop() } }
                else {
                    Button("试运行") { run.run(action: action, text: example, config: action.isLocal ? nil : engines.selectedChatEngine) }
                        .disabled(example.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).buttonStyle(KOKPrimaryButtonStyle(height: 30))
                }
            }
            Divider()
            ActionOutputView(run: run)
        }.padding(22).frame(width: 520, height: 458).background(KOKColor.surface)
            .onDisappear { run.reset() }
    }
}
