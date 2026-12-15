//
//  ScreenshotCapture.swift
//  KoK
//
//  独立截图：框选屏幕区域，直接把原图放进剪贴板。
//
//  为什么用系统的交互式截图（⇧⌘4 那套 UI）：用户已经会用了；
//  不自己造选择框，也不把截图先塞进提问面板。
//
//  截图原图不经过「送模型前压缩」那条链路——粘贴到别的 App 时应该保持原始分辨率。
//

import AppKit
import CoreGraphics

@MainActor
enum ScreenshotCapture {
    
    enum CaptureError: LocalizedError {
        case permissionDenied
        case cancelled
        case failed(String)
        
        var errorDescription: String? {
            switch self {
            case .permissionDenied:
                return "需要「屏幕录制」权限：系统设置 ▸ 隐私与安全性 ▸ 屏幕录制，勾选 KoK 后重开 App"
            case .cancelled:
                return "已取消截图"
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
    
    /// 调系统的交互式截图；用户框选或按 Esc 取消。
    /// 返回原始 PNG 数据，不做缩放。
    static func captureInteractivePNG() async throws -> Data {
        guard hasPermission else {
            requestPermission()
            throw CaptureError.permissionDenied
        }
        
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("kok-shot-\(UUID().uuidString).png")
            .path
        defer { try? FileManager.default.removeItem(atPath: path) }
        
        // screencapture 会一直等到用户框完或按 Esc，不能占着主线程
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                // -i 交互式框选，-x 不发声，-t png 明确格式
                process.arguments = ["-i", "-x", "-t", "png", path]
                
                do {
                    try process.run()
                    process.waitUntilExit()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: CaptureError.failed(error.localizedDescription))
                }
            }
        }
        
        // 取消时 screencapture 不会产出文件，靠这个区分「取消」和「失败」
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), !data.isEmpty else {
            throw CaptureError.cancelled
        }
        
        return data
    }
    
    /// 截图并复制到剪贴板的结果：界面层用它写提示，并提供「恢复原剪贴板」。
    struct CopyResult {
        let width: Int
        let height: Int
        let byteCount: Int
        /// 截图写进剪贴板之后的 changeCount：只有剪贴板还停在这一版时，
        /// 才恢复用户原来的内容（否则会把用户之后复制的东西冲掉）
        let changeCount: Int
        /// 截图之前用户剪贴板里的内容
        let snapshot: ClipboardSnapshot
    }

    /// 框选后直接复制到剪贴板：不打开面板、不进入对话。
    /// 覆盖剪贴板之前先留一份快照——「截图」不该顺手清掉用户刚复制的东西。
    @discardableResult
    static func copyInteractiveToPasteboard() async throws -> CopyResult {
        let pasteboard = NSPasteboard.general
        let snapshot = ClipboardSnapshot(pasteboard)

        let data = try await captureInteractivePNG()

        guard let image = NSImage(data: data) else {
            throw CaptureError.failed("无法解析截到的图")
        }

        // 同时给 PNG 和 TIFF：大多数 App 吃 PNG，少数老 App / 设计工具认 TIFF。
        let item = NSPasteboardItem()
        item.setData(data, forType: .png)
        if let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }

        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else {
            throw CaptureError.failed("写入剪贴板失败")
        }

        // 记下这张图是 KoK 自己写的：之后按住 ⌘3 时只认这一张
        // （用户很久以前复制的图片不会被当成这次的上下文）。
        ClipboardImageProvenance.noteWrite(to: pasteboard, label: "截图")
        
        let size = image.size
        Diagnostics.log("screenshot: 已复制到剪贴板  \(Int(size.width))×\(Int(size.height))")
        return CopyResult(
            width: Int(size.width),
            height: Int(size.height),
            byteCount: data.count,
            changeCount: pasteboard.changeCount,
            snapshot: snapshot
        )
    }
}
