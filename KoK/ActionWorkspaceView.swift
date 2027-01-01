import SwiftUI

struct ActionWorkspaceView: View {
    @ObservedObject private var model: ActionWorkspace
    @ObservedObject private var run: ActionRun
    @ObservedObject private var store: ActionStore
    @ObservedObject private var speech: ActionSpeech
    @ObservedObject private var engines = EngineManager.shared
    @FocusState private var focus: Field?
    private enum Field { case text, search }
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
                if model.chosen != nil {
                    Button { model.back() } label: { Image(systemName: "chevron.left").frame(width: 24, height: 26) }
                        .help("返回动作菜单").accessibilityLabel("返回动作菜单")
                }
                Text(model.chosen?.name ?? "动作").font(KOKType.title).lineLimit(1)
                Spacer()
                if model.chosen?.tool == nil && run.phase == .idle && !speech.active && (model.input.origin == nil || model.chosen == nil) { speechMenu }
                Button { settings(nil) } label: { Image(systemName: "slider.horizontal.3").frame(width: 26, height: 26) }
                    .help("管理动作").accessibilityLabel("管理动作")
                Button(action: close) { Image(systemName: "xmark").frame(width: 26, height: 26) }
                    .help("关闭（Esc）").accessibilityLabel("关闭")
            }
            .buttonStyle(IconButtonStyle())
            if let action = model.chosen, action.tool?.needsImage == true {
                ActionImagePicker(image: run.imageInput) { source in
                    model.execute(action, image: source)
                }.frame(height: 86).disabled(run.busy)
            } else if (run.phase == .idle && model.input.origin == nil) || model.chosen?.tool != nil {
                TextField(model.chosen?.tool == nil ? "输入或粘贴要处理的文字" : "粘贴一个网址", text: Binding(get: { model.input.text }, set: {
                    guard $0 != model.input.text else { return }
                    if model.chosen?.tool != nil { run.reset(); model.copied = false }
                    model.input = ActionInput(text: $0); model.notice = nil
                }), axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(2...5).font(KOKType.body)
                    .padding(10).background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10))
                    .focused($focus, equals: .text).accessibilityLabel("要处理的文字")
                    .disabled(speech.active)
            } else {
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
        .onChange(of: focus) { _, value in model.searchFocused = value == .search }
        .onChange(of: run.phase) { _, phase in if phase != .complete { resize(nil) } }
        .onDisappear { speech.cancel() }
    }

    private var speechMenu: some View {
        Menu {
            Text(VoiceRecognitionSettings.backend.sendsAudioToCloud ? "录音将发给腾讯云识别" : "使用系统语音识别")
            Text("最多 60 秒，转写后不会自动运行")
            if model.input.origin == nil {
                Button(model.input.text.isEmpty ? "说出原文" : "追加口述文字") { dictate(.source) }
            }
            if model.chosen == nil { Button("说出临时要求") { dictate(.instruction) } }
        } label: {
            Image(systemName: "mic").frame(width: 26, height: 26)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("用语音输入文字或要求").accessibilityLabel("语音输入")
    }

    private func dictate(_ destination: ActionSpeech.Destination) {
        guard !VoiceTypingController.shared.isActive, !ChatPanelController.shared.hasPendingChatPress,
              !ChatPanelController.shared.viewModel.isListening,
              !ChatPanelController.shared.viewModel.isTranscribing, !ScreenshotCapture.isActive,
              !LongScreenshotController.shared.isActive else { model.notice = "请先结束正在进行的语音或截图。"; return }
        model.notice = nil
        speech.start(destination) { destination, text, warning in
            if !text.isEmpty {
                if destination == .instruction {
                    model.query = [model.query, text].filter { !$0.isEmpty }.joined(separator: " ")
                    focus = .search
                } else {
                    model.input = ActionInput(text: ChatPanelController.appendingDictation(text, to: model.input.text))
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
        focus = model.input.text.isEmpty || model.chosen != nil ? .text : .search
    }

    private var disclosure: some View {
        let rows = model.choices
        let current = model.chosen ?? (rows.indices.contains(model.highlight) ? rows[model.highlight] : model.temporary)
        if current?.tool?.needsImage == true {
            return Text("本机识别剪贴板图片，也可选文件").font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary).lineLimit(2)
        }
        return Text(current?.isLocal == true ? "在本机处理 · 不发送原文" : (engines.selectedChatEngine.map { "原文和要求将发给「\($0.name)」" } ?? "AI 动作需先选择提问服务"))
            .font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary).lineLimit(2)
    }

    private var chooser: some View {
        let rows = model.choices
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(KOKColor.inkMuted)
                TextField("想怎么处理？搜动作，或写一句要求", text: $model.query)
                    .textFieldStyle(.plain).font(KOKType.body).focused($focus, equals: .search)
                    .onSubmit { model.chooseHighlighted() }
                if !model.query.isEmpty {
                    Button { model.query = ""; focus = .search } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(KOKColor.inkMuted).accessibilityLabel("清空要求")
                }
            }.padding(.horizontal, 10).frame(height: 36)
                .background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10))
            if model.query.isEmpty {
                HStack(spacing: 10) {
                    Text("本机快捷处理").foregroundStyle(KOKColor.inkMuted)
                    ForEach(["去空行、去重", "加序号", "转大写"], id: \.self) { phrase in
                        Button(phrase) {
                            model.query = phrase; model.highlight = model.choices.count; focus = .search
                        }.buttonStyle(KOKLinkButtonStyle())
                    }
                }.font(KOKType.caption)
            }
            Divider()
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
                            Text("写一句要求直接运行，或前往设置添加动作。")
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
                Text(focus == .text ? "Tab 选择动作" : "↑↓ 选择   ↩ 运行").font(KOKType.caption).foregroundStyle(KOKColor.inkMuted)
            }
        }
    }

    private func choice(_ action: KoKAction, index: Int, temporary: Bool) -> some View {
        Button { model.execute(action, adHoc: temporary) } label: {
            HStack(spacing: 10) {
                Image(systemName: temporary && !action.isLocal ? "text.cursor" : action.symbol)
                    .frame(width: 18).foregroundStyle(KOKColor.inkSecondary)
                Text(temporary ? action.recipe : action.name).lineLimit(1).font(KOKType.body)
                Spacer(minLength: 0)
                Text(action.isLocal ? "本机" : "AI").font(KOKType.caption)
                    .foregroundStyle(action.isLocal ? KOKColor.success : KOKColor.inkMuted)
                if let key = action.shortcut { Text(key.displayString).font(KOKType.caption) }
                if model.highlight == index { Image(systemName: "return").font(KOKType.caption) }
            }.padding(.horizontal, 10).frame(height: 37).contentShape(Rectangle())
                .background(model.highlight == index ? KOKColor.pressedFill : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).help(action.recipe)
            .onHover { inside in if inside { model.highlight = index } }
    }

    @ViewBuilder private func result(_ action: KoKAction) -> some View {
        Divider()
        if run.phase == .idle {
            ScrollView { Text(action.recipe).font(KOKType.body).frame(maxWidth: .infinity, alignment: .leading) }
            disclosure
        } else {
            ActionOutputView(run: run, resize: action.tool == nil ? resize : { _ in })
        }
        HStack {
            if model.isTemporary {
                Button {
                    var draft = action
                    draft.name = action.isLocal ? action.recipe.replacingOccurrences(of: " → ", with: " · ") : String(action.instruction.prefix(16))
                    settings(draft)
                } label: { Label("存为动作", systemImage: "plus") }
                    .buttonStyle(KOKTonalButtonStyle()).disabled(run.busy)
                    .help("只保存处理方法，不带入原文和结果")
            }
            if run.complete, run.imageOutput == nil, run.output.count <= SelectionProvider.maxTextLength {
                Button("继续处理") { model.continueWithResult() }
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
                Button(run.phase == .idle ? "运行" : "重试") { model.execute(action, adHoc: model.isTemporary) }
                    .buttonStyle(KOKPrimaryButtonStyle(height: 30))
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(model.input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.buttonStyle(KOKSubtleButtonStyle())
    }
}

struct ActionOutputView: View {
    @ObservedObject var run: ActionRun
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
                    Text(verbatim: run.output).font(.system(size: 15)).lineSpacing(4).textSelection(.enabled)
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
