import SwiftUI
import UniformTypeIdentifiers

/// 选择和预览图片不会触发模型请求。
struct ActionReferencePicker: View {
    @Binding var reference: ActionReference?
    var recognize: (() -> Void)?
    @State private var choosing = false
    @State private var previewing = false
    @State private var issue: String?
    @State private var capturing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if let reference {
                    Button { previewing = true } label: {
                        thumbnail(reference)
                            .frame(width: 63, height: 45)
                            .background(KOKColor.surfaceSubtle, in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain).help("查看将发送的参考图").accessibilityLabel("查看参考图")
                        .popover(isPresented: $previewing) {
                            thumbnail(reference).frame(width: 360, height: 270).padding(8)
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("参考图").font(KOKType.control)
                        Text(reference.attachment.dimensionText).font(KOKType.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if let recognize {
                        Button("本机提取文字", action: recognize).buttonStyle(KOKLinkButtonStyle())
                    }
                    Button {
                        self.reference = nil
                        issue = nil
                    } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("移除参考图").accessibilityLabel("移除参考图")
                } else {
                    Button { capture() } label: { Label("框选截图", systemImage: "viewfinder") }
                    Button { choosing = true } label: { Label("选择图片", systemImage: "photo") }
                    Button {
                        load {
                            guard let item = try ActionReference.read(.general) else {
                                throw ActionProblem("剪贴板里没有图片，请复制一张图片。")
                            }
                            return item
                        }
                    } label: { Label("粘贴图片", systemImage: "doc.on.clipboard") }
                    Spacer(minLength: 0)
                }
            }.buttonStyle(KOKLinkButtonStyle()).disabled(capturing)
            if let issue { Text(issue).font(KOKType.caption).foregroundStyle(KOKColor.danger).lineLimit(2) }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.image]) { result in
            load { try ActionReference(file: result.get()) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.count == 1, let file = urls.first, file.isFileURL else { return false }
            load { try ActionReference(file: file) }
            return true
        }
    }

    @ViewBuilder private func thumbnail(_ item: ActionReference) -> some View {
        if let image = item.attachment.previewImage { Image(nsImage: image).resizable().scaledToFit() }
    }

    private func load(_ source: () throws -> ActionReference) {
        issue = nil
        do { reference = try source() }
        catch CocoaError.userCancelled { }
        catch { issue = error.localizedDescription }
    }

    private func capture() {
        guard !capturing, !ScreenshotCapture.isActive else { return }
        capturing = true
        issue = nil
        let window = NSApp.keyWindow
        let parent = window?.sheetParent
        Task { @MainActor in
            let alpha = window?.alphaValue ?? 1
            let parentAlpha = parent?.alphaValue ?? 1
            window?.alphaValue = 0
            parent?.alphaValue = 0
            defer {
                window?.alphaValue = alpha
                parent?.alphaValue = parentAlpha
                if window?.isVisible == true { window?.makeKeyAndOrderFront(nil) }
                capturing = false
            }
            do {
                try await Task.sleep(for: .milliseconds(140))
                if case .reference(let shot) = try await ScreenshotCapture.captureWithEditor(forReference: true) {
                    reference = try ActionReference(data: shot.pngData)
                }
            } catch ScreenshotCapture.CaptureError.cancelled { }
            catch { issue = error.localizedDescription }
        }
    }
}
