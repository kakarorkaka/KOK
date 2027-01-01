import SwiftUI
import UniformTypeIdentifiers

struct ActionImagePicker: View {
    let image: CGImage?
    let process: (ActionImage.Source?) -> Void
    @State private var choosing = false
    @State private var issue: String?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.none).scaledToFit()
                } else {
                    Image(systemName: "photo").font(.title2).foregroundStyle(KOKColor.inkMuted)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("待识别图片")
            VStack(alignment: .leading, spacing: 9) {
                Button("粘贴图片") {
                    issue = nil
                    process(ActionImage.clipboardSource())
                }
                Button("选择图片…") { choosing = true }
                if let issue { Text(issue).font(KOKType.caption).foregroundStyle(KOKColor.danger) }
            }.buttonStyle(KOKSubtleButtonStyle())
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.image]) { result in
            do {
                let url = try result.get()
                issue = nil
                process(.file(url))
            } catch { issue = "无法打开图片，请重新选择。" }
        }
    }
}

/// 「发现」和「我的动作」共用同一试用入口，示例与真实输入均走 ActionRun。
struct ActionToolTrial: View {
    let action: KoKAction
    let tool: ActionTool
    let shared: Bool
    let saved: (() -> Void)?
    @StateObject private var run = ActionRun()
    @Environment(\.dismiss) private var dismiss
    @State private var url: String
    @State private var issue: String?
    @State private var copied = false

    init(action: KoKAction, tool: ActionTool, shared: Bool = false, saved: (() -> Void)? = nil) {
        self.action = action
        self.tool = tool
        self.shared = shared
        self.saved = saved
        _url = State(initialValue: tool.needsImage ? "" : tool.sampleURL)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ActionLabel(title: action.name, subtitle: tool.summary, icon: tool.symbol)
            HStack {
                Text(tool.needsImage ? "图片" : "网址").font(.headline)
                Spacer()
                Button("恢复示例") { example() }.buttonStyle(KOKLinkButtonStyle())
            }
            if tool.needsImage {
                ActionImagePicker(image: run.imageInput) { perform(image: $0) }.frame(height: 110)
            } else {
                TextField("粘贴网址", text: Binding(get: { url }, set: {
                    // macOS 输入框获得焦点时可能回写当前值，保留已运行的示例。
                    guard $0 != url else { return }
                    url = $0
                    copied = false
                    issue = nil
                    run.reset()
                }), axis: .vertical)
                    .lineLimit(2...3).textFieldStyle(.plain).font(KOKType.body)
                    .padding(10).background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9))
                HStack {
                    Text("只处理网址，不访问网页。").font(KOKType.control).foregroundStyle(.secondary)
                    Spacer()
                    Button("试运行") { perform() }.disabled(url.isEmpty).keyboardShortcut(.return, modifiers: [.command])
                }
            }
            Divider()
            if run.phase == .idle {
                Text("点「试运行」查看结果").foregroundStyle(.secondary)
                Spacer()
            } else {
                ActionOutputView(run: run)
            }
            if let issue { Text(issue).font(KOKType.caption).foregroundStyle(KOKColor.danger) }
            if shared { Text("分享动作将以停用状态保存，请核对后再启用。").font(KOKType.caption) }
            HStack {
                if run.complete {
                    Button(copied ? "已复制" : (run.imageOutput == nil ? "复制结果" : "复制二维码")) {
                        copied = run.copyOutput()
                        issue = copied ? nil : "复制失败，请重试。"
                    }
                }
                if run.busy { Button("停止") { run.stop() } }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                if let saved {
                    Button("添加到我的动作") {
                        var draft = action
                        draft.id = UUID()
                        draft.name = availableActionName(action.name)
                        do {
                            try ActionStore.shared.save(draft)
                            saved()
                        } catch { issue = error.localizedDescription }
                    }.buttonStyle(KOKPrimaryButtonStyle(height: 30))
                }
            }
        }.padding(22).frame(width: 530, height: 515)
            .onAppear { example() }
            .onDisappear { run.reset() }
    }

    private func example() {
        if tool.needsImage {
            do { perform(image: .sample(try ActionImage.sample(tool))) }
            catch { run.reset(); issue = error.localizedDescription }
        } else {
            url = tool.sampleURL
            perform()
        }
    }

    private func perform(image: ActionImage.Source? = nil) {
        copied = false
        issue = nil
        run.run(action: action, text: url, config: nil, image: image)
    }
}
