import AppKit
import CoreImage.CIFilterBuiltins
import ImageIO
import Vision

/// 固定的本机能力。分享文件只携带枚举值，不能指定图片路径、网址或脚本。
nonisolated enum ActionTool: String, Codable, CaseIterable, Sendable {
    case readText, readQR, cleanLink, makeQR

    var needsImage: Bool { self == .readText || self == .readQR }
    var name: String {
        switch self {
        case .readText: "提取图中文字"
        case .readQR: "识别二维码"
        case .cleanLink: "清理链接"
        case .makeQR: "链接转二维码"
        }
    }
    var symbol: String {
        switch self {
        case .readText: "text.viewfinder"
        case .readQR: "qrcode.viewfinder"
        case .cleanLink: "link"
        case .makeQR: "qrcode"
        }
    }
    var summary: String {
        switch self {
        case .readText: "把截图或照片里的文字转成可复制的文本"
        case .readQR: "读出图片里的网址或文字，先预览再复制"
        case .cleanLink: "移除常见跟踪参数，保留页面和定位信息"
        case .makeQR: "把网址变成二维码，方便用手机扫码打开"
        }
    }
    var guide: String {
        needsImage ? "复制图片后运行，也可以直接选择图片文件。" : "选中或粘贴一个以 http:// 或 https:// 开头的网址。"
    }
    var sampleURL: String {
        self == .cleanLink ? "https://example.com/guide?id=42&utm_source=chat&utm_medium=share#intro" : "https://example.com/guide"
    }
}

enum ActionImage {
    static let bitmapTypes: [NSPasteboard.PasteboardType] = [
        .png, .init("public.jpeg"), .init("org.webmproject.webp"), .init("public.heic"),
        .init("public.heif"), .init("com.compuserve.gif"), .init("public.avif"), .init("com.microsoft.bmp"), .tiff
    ]

    static func clipboard(_ board: NSPasteboard = .general) -> Data? {
        let available = Set(board.types ?? [])
        for type in bitmapTypes where available.contains(type) {
            if let data = board.data(forType: type), !data.isEmpty { return data }
        }
        return nil
    }

    static func clipboardSource() -> Source? {
        clipboard().map(Source.clipboard)
    }

    static func sample(_ tool: ActionTool) throws -> CGImage {
        if tool == .readQR { return try qrCode(tool.sampleURL) }
        let image = NSImage(size: NSSize(width: 510, height: 164), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            for (index, line) in ["设计评审  Design review", "周五上午   10:30"].enumerated() {
                (line as NSString).draw(at: NSPoint(x: 32, y: 90 - 58 * index), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 40, weight: index == 0 ? .semibold : .regular),
                    .foregroundColor: NSColor.black
                ])
            }
            return true
        }
        guard let result = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw ActionProblem("示例图片无法显示，请换一张图片。")
        }
        return result
    }

    static func qrCode(_ url: String) throws -> CGImage {
        let data = Data(url.utf8)
        guard data.count <= 2_000 else { throw ActionProblem("网址太长，请先缩短再生成二维码。") }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let code = filter.outputImage else { throw ActionProblem("无法生成二维码，请检查网址。") }
        // 四周留出完整静区，并按模块整数倍放大，复制后仍可以扫描。
        let rect = code.extent.insetBy(dx: -4, dy: -4)
        let scale = max(4, floor(900 / rect.width))
        let padded = code.composited(over: CIImage(color: .white)).cropped(to: rect)
            .transformed(by: .init(scaleX: scale, y: scale))
        guard let image = CIContext().createCGImage(padded, from: padded.extent) else {
            throw ActionProblem("无法生成二维码，请重试。")
        }
        return image
    }

    nonisolated enum Source: Sendable {
        case clipboard(Data), file(URL), sample(CGImage)

        func decoded() async throws -> CGImage {
            let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                let source: CGImageSource?
                let limit = 64 * 1024 * 1024
                switch self {
                case .sample(let image): return image
                case .clipboard(let data):
                    guard data.count <= limit else { return nil }
                    source = CGImageSourceCreateWithData(data as CFData, nil)
                case .file(let url):
                    guard url.isFileURL, let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                          info.isRegularFile == true, let size = info.fileSize, size <= limit else { return nil }
                    source = CGImageSourceCreateWithURL(url as CFURL, nil)
                }
                guard let source, CGImageSourceGetCount(source) > 0 else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 4096,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }.value
            guard let image else { throw ActionProblem("图片无法读取，请选择 64 MB 以内的图片。") }
            return image
        }
    }

    static func recognize(_ tool: ActionTool, in image: CGImage) async throws -> String {
        if tool == .readText {
            do { return try await ScreenshotTextRecognizer.recognizeText(in: image) }
            catch { throw ActionProblem("没有读到文字，请换一张清晰的图片。") }
        }
        let codes = try await Task.detached(priority: .userInitiated) {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return (request.results ?? []).compactMap(\.payloadStringValue).filter { !$0.isEmpty }
        }.value
        guard !codes.isEmpty else { throw ActionProblem("没有识别到二维码，请保留完整边框再试。") }
        return codes.joined(separator: "\n")
    }
}
