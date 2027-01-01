//
//  ScreenshotAnnotation.swift
//  KoK
//
//  截图标注的数据模型、撤销栈、合成渲染与马赛克像素化。
//  浮动选区只负责收集手势和显示，真正的「最终图片」统一从这里渲染。
//

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - 颜色

struct ScreenshotInk: Equatable, Hashable {
    let red: CGFloat
    let green: CGFloat
    let blue: CGFloat

    init(hex: UInt32) {
        red = CGFloat((hex >> 16) & 0xFF) / 255
        green = CGFloat((hex >> 8) & 0xFF) / 255
        blue = CGFloat(hex & 0xFF) / 255
    }

    var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }

    static let red = ScreenshotInk(hex: 0xFF3B30)
    static let yellow = ScreenshotInk(hex: 0xFFD60A)
    static let green = ScreenshotInk(hex: 0x30D158)
    static let blue = ScreenshotInk(hex: 0x0A84FF)
    static let white = ScreenshotInk(hex: 0xFFFFFF)
    static let black = ScreenshotInk(hex: 0x111111)

    static let palette: [ScreenshotInk] = [
        .red, .yellow, .green, .blue, .white, .black,
    ]

    /// 无障碍朗读用：六个色板原来共用同一个标签，读屏分不出选了哪个颜色。
    var accessibilityName: String {
        switch self {
        case .red: return "红"
        case .yellow: return "黄"
        case .green: return "绿"
        case .blue: return "蓝"
        case .white: return "白"
        case .black: return "黑"
        default: return "自定义"
        }
    }
}

// MARK: - 工具

enum ScreenshotTool: String, CaseIterable, Identifiable {
    case rectangle
    case ellipse
    case arrow
    case brush
    case mosaic
    case text

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rectangle: return "矩形"
        case .ellipse: return "椭圆"
        case .arrow: return "箭头"
        case .brush: return "画笔"
        case .mosaic: return "马赛克"
        case .text: return "文字"
        }
    }

    var symbolName: String {
        switch self {
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .brush: return "pencil"
        case .mosaic: return "square.grid.3x3.fill"
        case .text: return "t.square"
        }
    }

    static let lineWidths: [CGFloat] = [2, 4, 6]
    static let defaultLineWidth: CGFloat = 4
    static let textFontSize: CGFloat = 18
}

// MARK: - 标注模型

enum ScreenshotAnnotation: Equatable {
    case rectangle(rect: CGRect, ink: ScreenshotInk, lineWidth: CGFloat)
    case ellipse(rect: CGRect, ink: ScreenshotInk, lineWidth: CGFloat)
    case arrow(start: CGPoint, end: CGPoint, ink: ScreenshotInk, lineWidth: CGFloat)
    case brush(points: [CGPoint], ink: ScreenshotInk, lineWidth: CGFloat)
    case mosaic(rect: CGRect)
    case text(origin: CGPoint, text: String, ink: ScreenshotInk, fontSize: CGFloat)
}

struct ScreenshotAnnotationHistory {
    private(set) var annotations: [ScreenshotAnnotation] = []
    private var undoStack: [[ScreenshotAnnotation]] = []
    private var redoStack: [[ScreenshotAnnotation]] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    mutating func append(_ annotation: ScreenshotAnnotation) {
        undoStack.append(annotations)
        annotations.append(annotation)
        redoStack.removeAll()
    }

    @discardableResult
    mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(annotations)
        annotations = previous
        return true
    }

    @discardableResult
    mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(annotations)
        annotations = next
        return true
    }
}

// MARK: - 渲染

struct ScreenshotRenderedImage {
    let pngData: Data
    let tiffData: Data?
    let pixelWidth: Int
    let pixelHeight: Int
}

@MainActor
enum ScreenshotAnnotationRenderer {
    static let textFontSize: CGFloat = 18
    static let selectionBorderWidth: CGFloat = 2

    /// 把一组标注画进当前 graphics context。
    ///
    /// 坐标统一使用「屏幕点坐标、左下角为原点」。截图选区在导出时只会
    /// 平移，不改变坐标方向，因此实时画面和最终图片共用这一套绘制逻辑。
    static func draw(
        annotations: [ScreenshotAnnotation],
        screenPointSize: CGSize,
        pixelatedImage: NSImage?,
        clipRect: CGRect? = nil
    ) {
        guard !annotations.isEmpty, NSGraphicsContext.current != nil else { return }

        NSGraphicsContext.saveGraphicsState()
        if let clipRect {
            NSBezierPath(rect: clipRect).addClip()
        }

        for annotation in annotations {
            switch annotation {
            case .rectangle(let rect, let ink, let lineWidth):
                let path = NSBezierPath(rect: rect.standardized)
                stroke(path, ink: ink, lineWidth: lineWidth)
            case .ellipse(let rect, let ink, let lineWidth):
                let path = NSBezierPath(ovalIn: rect.standardized)
                stroke(path, ink: ink, lineWidth: lineWidth)
            case .arrow(let start, let end, let ink, let lineWidth):
                let path = arrowPath(start: start, end: end, lineWidth: lineWidth)
                stroke(path, ink: ink, lineWidth: lineWidth)
            case .brush(let points, let ink, let lineWidth):
                drawBrush(points: points, ink: ink, lineWidth: lineWidth)
            case .mosaic(let rect):
                drawMosaic(rect: rect.standardized, screenPointSize: screenPointSize, pixelatedImage: pixelatedImage)
            case .text(let origin, let text, let ink, let fontSize):
                drawText(text, at: origin, ink: ink, fontSize: fontSize)
            }
        }

        NSGraphicsContext.restoreGraphicsState()
    }

    /// 生成最终要写入剪贴板或保存的图片。
    /// - Parameters:
    ///   - screenImage: 整屏冻结图，size 使用屏幕点数。
    ///   - screenPointSize: 屏幕点数尺寸，用于与屏幕坐标对齐。
    ///   - screenScale: 屏幕倍率（Retina 为 2）。
    static func renderFinal(
        screenCGImage: CGImage,
        pixelatedImage: NSImage?,
        screenPointSize: CGSize,
        screenScale: CGFloat,
        selection: CGRect,
        annotations: [ScreenshotAnnotation]
    ) -> ScreenshotRenderedImage? {
        guard let finalImage = renderPixels(screenCGImage: screenCGImage, pixelatedImage: pixelatedImage,
                                             screenPointSize: screenPointSize, screenScale: screenScale,
                                             selection: selection, annotations: annotations),
              let pngData = encode(finalImage, type: .png) else { return nil }
        return ScreenshotRenderedImage(
            pngData: pngData,
            tiffData: encode(finalImage, type: .tiff),
            pixelWidth: finalImage.width,
            pixelHeight: finalImage.height
        )
    }

    /// 提问只需要模型能看到的尺寸。完整分辨率保留给复制、保存和 OCR。
    static func renderQuestion(
        screen: ScreenshotScreen, selection: CGRect, annotations: [ScreenshotAnnotation], screenRect: CGRect?
    ) -> SelectionProvider.Capture? {
        let scale = min(screen.scale, ImageEncoder.maxDimension / max(selection.width, selection.height, 1))
        guard let pixels = renderPixels(screenCGImage: screen.cgImage, pixelatedImage: screen.pixelatedImage,
                                        screenPointSize: screen.pointSize, screenScale: scale,
                                        selection: selection, annotations: annotations),
              let image = ImageEncoder.encodeThumbnail(pixels) else { return nil }
        return .init(image: image, label: "截图", screenRect: screenRect)
    }

    private static func renderPixels(
        screenCGImage: CGImage, pixelatedImage: NSImage?, screenPointSize: CGSize, screenScale: CGFloat,
        selection: CGRect, annotations: [ScreenshotAnnotation]
    ) -> CGImage? {
        guard selection.width > 0, selection.height > 0, screenScale > 0 else { return nil }

        let pixelWidth = max(1, Int((selection.width * screenScale).rounded()))
        let pixelHeight = max(1, Int((selection.height * screenScale).rounded()))
        let colorSpace = screenCGImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) ?? CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        )
        guard let context else { return nil }

        // CGContext 用像素坐标；先把点坐标平移到选区、再按像素/点倍率放大。
        context.interpolationQuality = .high
        context.scaleBy(
            x: CGFloat(pixelWidth) / selection.width,
            y: CGFloat(pixelHeight) / selection.height
        )
        context.translateBy(x: -selection.minX, y: -selection.minY)
        context.draw(
            screenCGImage,
            in: CGRect(origin: .zero, size: screenPointSize)
        )

        let graphics = NSGraphicsContext(cgContext: context, flipped: false)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        draw(
            annotations: annotations,
            screenPointSize: screenPointSize,
            pixelatedImage: pixelatedImage,
            clipRect: selection
        )
        NSGraphicsContext.restoreGraphicsState()

        return context.makeImage()
    }

    private static func encode(_ image: CGImage, type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            type.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    // MARK: - 具体绘制

    private static func stroke(_ path: NSBezierPath, ink: ScreenshotInk, lineWidth: CGFloat) {
        path.lineWidth = max(1, lineWidth)
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        ink.nsColor.setStroke()
        path.stroke()
    }

    private static func arrowPath(start: CGPoint, end: CGPoint, lineWidth: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0.01 else { return path }

        path.move(to: start)
        path.line(to: end)

        let angle = atan2(dy, dx)
        let headLength = min(length, max(10, lineWidth * 3.5))
        let spread = CGFloat.pi / 7
        let left = CGPoint(
            x: end.x - headLength * cos(angle - spread),
            y: end.y - headLength * sin(angle - spread)
        )
        let right = CGPoint(
            x: end.x - headLength * cos(angle + spread),
            y: end.y - headLength * sin(angle + spread)
        )
        path.move(to: left)
        path.line(to: end)
        path.line(to: right)
        return path
    }

    private static func drawBrush(points: [CGPoint], ink: ScreenshotInk, lineWidth: CGFloat) {
        guard let first = points.first else { return }

        if points.count == 1 {
            let radius = max(1, lineWidth / 2)
            ink.nsColor.setFill()
            NSBezierPath(
                ovalIn: CGRect(
                    x: first.x - radius,
                    y: first.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
            ).fill()
            return
        }

        let path = NSBezierPath()
        path.move(to: first)
        for point in points.dropFirst() {
            path.line(to: point)
        }
        stroke(path, ink: ink, lineWidth: lineWidth)
    }

    private static func drawMosaic(
        rect: CGRect,
        screenPointSize: CGSize,
        pixelatedImage: NSImage?
    ) {
        guard let pixelatedImage, rect.width > 0, rect.height > 0 else { return }

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        NSGraphicsContext.current?.imageInterpolation = .none
        pixelatedImage.draw(
            in: NSRect(origin: .zero, size: screenPointSize),
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: false,
            hints: nil
        )
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func drawText(_ text: String, at origin: CGPoint, ink: ScreenshotInk, fontSize: CGFloat) {
        guard !text.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: ink.nsColor,
        ]
        NSAttributedString(string: text, attributes: attributes).draw(at: origin)
    }
}

// MARK: - 图像工具

@MainActor
enum ScreenshotImageUtilities {
    /// 把整屏图做成同样尺寸的马赛克图。区块按点数对齐，Retina 下自动乘倍率。
    static func pixelatedImage(from image: CGImage, scale: CGFloat, blockSizePoints: CGFloat = 10) -> NSImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0, scale > 0 else { return nil }

        let blockSize = max(2, Int((blockSizePoints * scale).rounded()))
        let smallWidth = max(1, (width + blockSize - 1) / blockSize)
        let smallHeight = max(1, (height + blockSize - 1) / blockSize)
        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        guard let smallContext = CGContext(
            data: nil,
            width: smallWidth,
            height: smallHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ), let fullContext = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        smallContext.interpolationQuality = .high
        smallContext.draw(image, in: CGRect(x: 0, y: 0, width: smallWidth, height: smallHeight))
        guard let smallImage = smallContext.makeImage() else { return nil }

        fullContext.interpolationQuality = .none
        fullContext.draw(smallImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixelated = fullContext.makeImage() else { return nil }

        return NSImage(
            cgImage: pixelated,
            size: NSSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        )
    }
}
