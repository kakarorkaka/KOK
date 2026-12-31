import SwiftUI

/// 试用只运行转写后的处理阶段。录音、剪贴板和插入仅由真实快捷键触发。
struct VoiceActionCreator: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var engines = EngineManager.shared
    @AppStorage(VoiceRecognitionSettings.backendKey) private var backendRaw = VoiceRecognitionBackend.builtinHyASR.rawValue
    private let editing: VoiceActionBinding?
    private let onSaved: () -> Void
    private let exampleService: String?
    @State private var plan: VoiceActionPlan
    @State private var name: String
    @State private var shortcut: ActionShortcut?
    @State private var sample = "明天上午十点前把报价发给小林，再约他周五聊一下。"
    @State private var result = ""
    @State private var problem: String?
    @State private var work: Task<Void, Never>?

    init(editing: VoiceActionBinding? = nil, initial: VoiceActionPlan = .init(),
         suggestedName: String? = nil, exampleService: String? = nil, onSaved: @escaping () -> Void = {}) {
        self.editing = editing
        self.onSaved = onSaved
        self.exampleService = exampleService
        _plan = State(initialValue: editing?.plan ?? initial)
        _name = State(initialValue: editing?.name ?? suggestedName ?? initial.name)
        _shortcut = State(initialValue: editing?.shortcut)
    }

    private var backend: VoiceRecognitionBackend {
        if exampleService != nil { return .system }
        return VoiceRecognitionBackend(rawValue: backendRaw) ?? .builtinHyASR
    }

    private var service: String {
        if let exampleService { return exampleService }
        guard let config = engines.selectedChatEngine else { return "未选择提问服务" }
        return [config.name, URL(string: config.apiURL)?.host].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Label(editing == nil ? "试用语音动作" : "编辑语音动作", systemImage: "waveform").font(KOKType.title)
                Spacer()
                Text("按住说话，松开执行").font(KOKType.caption).foregroundStyle(.secondary)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("换个做法")
                        Picker("处理方式", selection: Binding(get: { plan.steps.last ?? .speech }, set: changeStep)) {
                            Text("原样转写").tag(VoiceActionPlan.Step.speech)
                            Text("翻译成英文").tag(VoiceActionPlan.Step.translate)
                            Text("整理成待办").tag(VoiceActionPlan.Step.todo)
                        }.labelsHidden().pickerStyle(.segmented)
                        if plan.translates {
                            Picker("英文风格", selection: $plan.tone) {
                                ForEach(VoiceActionPlan.Tone.allCases, id: \.self) { Text($0.title).tag($0) }
                            }.labelsHidden().frame(width: 94)
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("模拟转写").font(.headline)
                            Spacer()
                            Button("换个例子") {
                                sample = sample.hasPrefix("明天") ? "周三预约体检，周五下午交项目报告。" : "明天上午十点前把报价发给小林，再约他周五聊一下。"
                            }.buttonStyle(KOKLinkButtonStyle())
                        }
                        TextField("输入模拟转写，不会录音", text: $sample, axis: .vertical)
                            .lineLimit(2...4).textFieldStyle(.roundedBorder)
                        HStack {
                            Text(plan.requiresModel ? "试用会将文字发给「\(service)」，可能消耗额度。" : "本机预览，不录音、不写回。")
                                .font(KOKType.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("试运行") { trial() }.disabled(sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if !result.isEmpty {
                            Divider()
                            Text(result).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }.padding(14).background(KOKAccent.base.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                    HStack {
                        Text("结果去哪里")
                        Picker("松开以后", selection: $plan.delivery) {
                            Text("浮窗预览").tag(VoiceActionPlan.Delivery.preview)
                            Text("输入到光标处").tag(VoiceActionPlan.Delivery.insert)
                            Text("复制到剪贴板").tag(VoiceActionPlan.Delivery.copy)
                        }.labelsHidden().pickerStyle(.segmented)
                    }
                    HStack {
                        Text("动作名称")
                        TextField("名称", text: $name).textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Text("快捷键")
                        if shortcut == nil { Text("可稍后设置，设置后才能启用").foregroundStyle(.secondary).font(KOKType.caption) }
                        Spacer()
                        ActionShortcutPicker(shortcut: $shortcut)
                    }
                    Text(disclosure).font(KOKType.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(2).disabled(work != nil)
            }
            Divider()
            HStack {
                if work != nil {
                    ProgressView().controlSize(.small)
                    Button("停止") { stop() }
                } else if let problem {
                    Text(problem).foregroundStyle(KOKColor.danger).font(KOKType.caption).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("取消") { stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Button(editing == nil ? "存为新动作" : "保存") { save() }
                    .buttonStyle(KOKPrimaryButtonStyle(height: 30)).disabled(work != nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(22).frame(width: 570, height: 574)
        .onDisappear { stop() }
        .onChange(of: sample) { _, _ in result = ""; problem = nil }
        .onChange(of: plan) { old, new in
            if old.steps != new.steps || old.tone != new.tone { result = ""; problem = nil }
            if name == old.name { name = new.name }
        }
        .onChange(of: VoiceActionBinding.serviceID(engines.selectedChatEngine)) { _, _ in resetService() }
        .onChange(of: backendRaw) { _, _ in resetService() }
    }

    private func changeStep(_ step: VoiceActionPlan.Step) {
        let defaultName = name == plan.name || name == "说中文，输入英文"
        plan.steps = step == .speech ? [.speech] : [.speech, step]
        if !plan.translates { plan.tone = .natural }
        if defaultName { name = plan.name }
    }
    private var disclosure: String {
        var text = backend.sendsAudioToCloud ? "运行时录音和热词使用腾讯云（\(backend.title)），启动失败可能回落系统识别。" : "运行时使用系统语音识别。"
        if plan.requiresModel { text += "转写文字会发给「\(service)」。" }
        if plan.delivery == .insert { text += "插入需要辅助功能权限，按听写历史设置保存。请避开敏感输入框。" }
        if plan.delivery == .copy { text += "成功后会替换剪贴板内容。" }
        return text
    }
    private func resetService() { stop(); result = ""; problem = "服务已变化，请重新核对。" }
    private func stop() { work?.cancel(); work = nil }
    private func trial() {
        guard work == nil else { return }
        problem = nil
        result = ""
        let config = engines.selectedChatEngine
        work = Task { @MainActor in
            defer { if !Task.isCancelled { work = nil } }
            do {
                let output = try await VoiceActionRuntime().process(sample, plan: plan, config: config)
                try Task.checkCancellation()
                result = output
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
    private func save() {
        do {
            let id = editing?.id ?? UUID()
            let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !VoiceActionStore.shared.items.contains(where: { $0.id != id && $0.name == clean }) else {
                throw ActionProblem("已有同名语音动作，请换个名字。")
            }
            try ActionHotKeys.shared.check(shortcut, excluding: id)
            let serviceID = plan.requiresModel ? VoiceActionBinding.serviceID(engines.selectedChatEngine) : nil
            if plan.requiresModel && serviceID == nil { throw ActionProblem("请先选择可用的提问服务。") }
            let enabled = shortcut != nil && (editing?.shortcut == nil || editing?.enabled == true)
            let binding = VoiceActionBinding(id: id, name: clean, plan: plan, shortcut: shortcut, enabled: enabled,
                backend: backend.rawValue, service: serviceID)
            try VoiceActionStore.shared.save(binding)
            onSaved()
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}
