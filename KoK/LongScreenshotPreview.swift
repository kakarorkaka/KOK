//
//  LongScreenshotPreview.swift
//  KoK
//
//  长截图结果窗口：滚动查看预览，复制或保存完整 PNG。
//

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class LongScreenshotPreviewModel: ObservableObject {
    let capture: LongScreenshotCaptureResult
    let previewImage: NSImage
    let warnings: [String]

    @Published var feedback: String?

    init(capture: LongScreenshotCaptureResult) {
        self.capture = capture
        self.previewImage = NSImage(
            cgImage: capture.previewImage,
            size: NSSize(
                width: capture.previewImage.width,
                height: capture.previewImage.height
            )
        )

        var warnings: [String] = []
        if capture.acceptedShiftCount == 0 {
            warnings.append("没有检测到滚动，结果与选区相同")
        }
        if capture.hadGap {
            warnings.append("有画面未能对齐，长图可能缺少一段")
        }
        if capture.stoppedAtLimit {
            warnings.append("已达到长度上限，后面的内容未采集")
        }
        self.warnings = warnings
    }
}

struct LongScreenshotPreviewView: View {
    @ObservedObject var model: LongScreenshotPreviewModel
    let onClose: () -> Void
    let onCopy: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header

            if !model.warnings.isEmpty {
                warningBanner
            }

            Rectangle()
                .fill(KOKColor.hairline)
                .frame(height: 1)

            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    Image(nsImage: model.previewImage)
                        .interpolation(.high)
                        .frame(maxWidth: .infinity)
                        // 读屏只知道这是张图；给它一个能听懂的说明。
                        .accessibilityLabel("长截图预览")
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(KOKColor.surfaceSubtle)

            Rectangle()
                .fill(KOKColor.hairline)
                .frame(height: 1)

            HStack(spacing: 10) {
                if let feedback = model.feedback, !feedback.isEmpty {
                    Text(feedback)
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.inkSecondary)
                } else {
                    Text("长图可在窗口中滚动预览；复制按完整 PNG 写入剪贴板")
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.inkMuted)
                }

                Spacer(minLength: 12)

                Button("保存") {
                    onSave()
                }
                .buttonStyle(KOKSubtleButtonStyle())

                Button("复制") {
                    onCopy()
                }
                .buttonStyle(KOKPrimaryButtonStyle())
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
        }
        .frame(minWidth: 600, minHeight: 480)
        .background(KOKColor.windowFallback)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                Circle()
                    .fill(KOKAccent.base.opacity(0.12))
                    .frame(width: 36, height: 36)
                Image(systemName: "scroll")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(KOKAccent.strong)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("长截图")
                    .font(KOKType.title)
                    .foregroundStyle(KOKColor.ink)
                Text("\(model.capture.pixelWidth) × \(model.capture.pixelHeight) px")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
            }

            Spacer(minLength: 12)

            Button("关闭") {
                onClose()
            }
            .buttonStyle(KOKSubtleButtonStyle())
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var warningBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(KOKColor.warning)
            Text(model.warnings.joined(separator: "；"))
                .font(KOKType.caption.weight(.medium))
                .foregroundStyle(KOKColor.inkSecondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .background(KOKColor.warning.opacity(0.09))
    }
}

@MainActor
final class LongScreenshotPreviewWindowController: NSObject, NSWindowDelegate {
    static let shared = LongScreenshotPreviewWindowController()

    private var window: NSWindow?
    private var model: LongScreenshotPreviewModel?

    private override init() {
        super.init()
    }

    func show(_ capture: LongScreenshotCaptureResult, autoSave: Bool = false) {
        let window = ensureWindow()
        let model = LongScreenshotPreviewModel(capture: capture)
        self.model = model
        window.contentView = NSHostingView(
            rootView: LongScreenshotPreviewView(
                model: model,
                onClose: { [weak self] in self?.window?.close() },
                onCopy: { [weak self] in self?.copyToPasteboard() },
                onSave: { [weak self] in self?.save() }
            )
        )
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if autoSave {
            DispatchQueue.main.async { [weak self] in
                self?.save()
            }
        }
    }

    private func ensureWindow() -> NSWindow {
        if let window {
            return window
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 700),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "KoK · 长截图"
        window.contentMinSize = NSSize(width: 600, height: 480)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hidesOnDeactivate = false
        window.center()
        window.delegate = self

        self.window = window
        return window
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        model = nil
    }

    private func copyToPasteboard() {
        guard let model else { return }
        let output = ScreenshotRenderedImage(
            pngData: model.capture.pngData,
            tiffData: nil,
            pixelWidth: model.capture.pixelWidth,
            pixelHeight: model.capture.pixelHeight
        )
        do {
            let result = try ScreenshotCapture.writeToPasteboard(output, label: "长截图")
            ChatPanelController.shared.recordScreenshotCopy(result)
            model.feedback = "已复制到剪贴板"
            // 反馈文字在窗口底部的小字里，读屏不一定读到；成功才播报。
            KOKAccessibility.announce("已复制")
        } catch {
            model.feedback = "复制失败：\(error.localizedDescription)"
        }
    }

    private func save() {
        guard let window, let model else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "KoK 长截图 \(Self.timestamp()).png"

        panel.beginSheetModal(for: window) { [weak self] response in
            Task { @MainActor in
                guard let self, response == .OK, let url = panel.url else { return }
                do {
                    try model.capture.pngData.write(to: url, options: .atomic)
                    self.model?.feedback = "已保存：\(url.lastPathComponent)"
                } catch {
                    self.model?.feedback = "保存失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: Date())
    }
}
