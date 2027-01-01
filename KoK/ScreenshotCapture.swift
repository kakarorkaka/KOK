//
//  ScreenshotCapture.swift
//  KoK
//
//  截图入口：冻结所有屏幕，交给自绘的截图浮层选区和标注，最后统一
//  写剪贴板或保存为 PNG。
//
//  截图原图不经过「送模型前压缩」那条链路——粘贴到别的 App 时应该保持原始分辨率。
//

import AppKit
import CoreGraphics
import ImageIO

/// 冻结下来的一整块屏幕。image 的 size 是屏幕点数，scale 是 Retina 倍率。
struct ScreenshotScreen {
    let screen: NSScreen
    let cgImage: CGImage
    let image: NSImage
    let pixelatedImage: NSImage?
    let pointSize: CGSize
    let scale: CGFloat
}

/// 长截图需要的选区：屏幕 + 屏幕内坐标（左下原点，点）+ 截图倍率。
struct ScreenshotLongSelection {
    let screen: NSScreen
    let rect: CGRect
    let scale: CGFloat
}

/// 独立截图与动作参考图保留标注编辑器。提问面板取图只接受一次拖选。
enum ScreenshotMode {
    case editor
    case reference
    case questionArea
}

/// 截图浮层完成后的结果。
enum ScreenshotOutcome {
    case copied(ScreenshotCapture.CopyResult)
    case questionTaken
    case questionArea(SelectionProvider.Capture)
    case saved(URL)
    /// 不写剪贴板，直接把这张图带回提问面板作为上下文。
    case context(ScreenshotRenderedImage)
    case reference(ScreenshotRenderedImage)
    /// 对当前选区做 OCR 并翻译整页文字。
    case translate(ScreenshotRenderedImage)
    /// 对当前选区进行手动滚动的长截图。
    case longScreenshot(ScreenshotLongSelection)
}

@MainActor
enum ScreenshotCapture {
    
    enum CaptureError: LocalizedError {
        case permissionDenied
        case cancelled
        case busy
        case failed(String)
        
        var errorDescription: String? {
            switch self {
            case .permissionDenied:
                return "需要「屏幕录制」权限：系统设置 ▸ 隐私与安全性 ▸ 屏幕录制，勾选 KoK 后重开 App"
            case .cancelled:
                return "已取消截图"
            case .busy:
                return "已经有一个截图正在进行"
            case .failed(let detail):
                return "截图失败：\(detail)"
            }
        }
    }
    
    static var hasPermission: Bool {
        CGPreflightScreenCaptureAccess()
    }
    
    /// 弹系统对话框并跳到「屏幕录制」设置页
    @discardableResult
    static func requestPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }
    
    /// 截图确认复制后的结果：界面层用它缓存「恢复原剪贴板」所需的快照。
    struct CopyResult {
        let width: Int
        let height: Int
        let byteCount: Int
        /// 截图写进剪贴板之后的 changeCount：只有剪贴板还停在这一版时，
        /// 才恢复用户原来的内容（否则会把用户之后复制的东西冲掉）
        let changeCount: Int
        /// 覆盖剪贴板之前用户剪贴板里的内容
        let snapshot: ClipboardSnapshot
    }

    private static var activeSession: ScreenshotOverlaySession?
    private static var isStartingCapture = false

    static func takeQuestionImage() -> SelectionProvider.Capture? { activeSession?.takeQuestionImage() }

    static var isActive: Bool {
        activeSession != nil || isStartingCapture
    }

    /// 新的截图流程：冻结屏幕 → 自绘选区和标注浮层 → 确认复制 / 保存 / 取消。
    static func captureWithEditor(forReference: Bool = false) async throws -> ScreenshotOutcome {
        try await capture(mode: forReference ? .reference : .editor)
    }

    /// 提问面板只需要模型可读的压缩图。原图不写到剪贴板，也不进入标注流程。
    static func captureQuestionArea() async throws -> SelectionProvider.Capture {
        guard case .questionArea(let selection) = try await capture(mode: .questionArea) else {
            throw CaptureError.failed("没有取到图片，请重新框选。")
        }
        return selection
    }

    private static func capture(mode: ScreenshotMode) async throws -> ScreenshotOutcome {
        guard hasPermission else {
            requestPermission()
            throw CaptureError.permissionDenied
        }
        guard activeSession == nil, !isStartingCapture else {
            throw CaptureError.busy
        }

        if mode != .questionArea {
            PointedSelection.shared.clear()
            RecentImageCopy.shared.discard()
        }
        isStartingCapture = true
        defer { isStartingCapture = false }
        if mode == .questionArea {
            // 先占用本次会话，再等待窗口服务器移除提问面板和描边。
            try await Task.sleep(for: .milliseconds(80))
        }
        let screens = try await captureScreens(includePixelation: mode != .questionArea)
        try Task.checkCancellation()

        let session = ScreenshotOverlaySession(screens: screens, mode: mode)
        activeSession = session
        defer {
            if activeSession === session {
                activeSession = nil
            }
        }
        return try await session.run()
    }

    /// 确认复制：写入剪贴板。快照在真正覆盖剪贴板之前才拍，
    /// 这样用户标注期间剪贴板里原来的内容不会被提前动到。
    static func writeToPasteboard(
        _ output: ScreenshotRenderedImage,
        label: String = "截图"
    ) throws -> CopyResult {
        let pasteboard = NSPasteboard.general
        let snapshot = WriteBack.originalSnapshot(on: pasteboard)

        // 同时给 PNG 和 TIFF：大多数 App 吃 PNG，少数老 App / 设计工具认 TIFF。
        let item = NSPasteboardItem()
        item.setData(output.pngData, forType: .png)
        if let tiff = output.tiffData {
            item.setData(tiff, forType: .tiff)
        }

        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else {
            _ = snapshot.restoreIfUnchanged(expected: pasteboard.changeCount)
            throw CaptureError.failed("写入剪贴板失败")
        }

        // 记下这张图是 KoK 自己写的：之后按住 ⌘3 时只认这一张
        // （用户很久以前复制的图片不会被当成这次的上下文）。
        ClipboardImageProvenance.noteWrite(to: pasteboard, label: label, isScreenshot: true)

        Diagnostics.log("screenshot: 已复制到剪贴板（\(label)）  \(output.pixelWidth)×\(output.pixelHeight)")
        return CopyResult(
            width: output.pixelWidth,
            height: output.pixelHeight,
            byteCount: output.pngData.count,
            changeCount: pasteboard.changeCount,
            snapshot: snapshot
        )
    }

    // MARK: - 冻结屏幕

    private static func captureScreens(includePixelation: Bool) async throws -> [ScreenshotScreen] {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            throw CaptureError.failed("没有可用的显示器")
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-screenshots-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var result: [ScreenshotScreen] = []
        for (index, screen) in screens.enumerated() {
            let path = directory.appendingPathComponent("display-\(index + 1).png")
            try await runScreencapture(displayIndex: index + 1, path: path.path)
            try Task.checkCancellation()

            guard let source = CGImageSourceCreateWithURL(path as CFURL, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw CaptureError.failed("无法读取第 \(index + 1) 块屏幕的截图")
            }

            let pointSize = screen.frame.size
            let scale = pointSize.width > 0 ? CGFloat(cgImage.width) / pointSize.width : 1
            let pixelated = includePixelation ? ScreenshotImageUtilities.pixelatedImage(from: cgImage, scale: scale) : nil
            result.append(
                ScreenshotScreen(
                    screen: screen,
                    cgImage: cgImage,
                    image: NSImage(cgImage: cgImage, size: pointSize),
                    pixelatedImage: pixelated,
                    pointSize: pointSize,
                    scale: scale
                )
            )
        }
        return result
    }

    private static func runScreencapture(displayIndex: Int, path: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                // -D 指定显示器，-x 不发声，-t png 明确格式
                process.arguments = ["-x", "-D", "\(displayIndex)", "-t", "png", path]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice

                do {
                    try process.run()
                    process.waitUntilExit()
                    if process.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        continuation.resume(
                            throwing: CaptureError.failed(
                                "screencapture 退出码 \(process.terminationStatus)"
                            )
                        )
                    }
                } catch {
                    continuation.resume(throwing: CaptureError.failed(error.localizedDescription))
                }
            }
        }
    }
}
