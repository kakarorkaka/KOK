//
//  LongScreenshotAssembler.swift
//  KoK
//
//  长截图的配准与增量拼接：
//  - 用 Vision 平移配准估计相邻两帧的纵向位移；
//  - 只把每帧底部新露出的行保存成独立条带，避免保留整帧；
//  - 收尾时再把基线 + 条带一次性合成为长图。
//

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

nonisolated enum LongScreenshotShift: Equatable {
    case unchanged
    case shift(Int)
    case rejected
}

nonisolated enum LongScreenshotShiftEstimator {
    static let bandTopRatio: CGFloat = 0.25
    static let bandBottomRatio: CGFloat = 0.15
    static let comparisonMaxWidth = 300
    static let maeThreshold: Double = 20

    static func estimateShift(current: CGImage, reference: CGImage) -> LongScreenshotShift {
        guard current.width == reference.width,
              current.height == reference.height,
              let currentBand = comparisonBand(current),
              let referenceBand = comparisonBand(reference),
              currentBand.width == referenceBand.width,
              currentBand.height == referenceBand.height
        else {
            return .rejected
        }

        if currentBand.pixels == referenceBand.pixels {
            return .unchanged
        }

        let request = VNTranslationalImageRegistrationRequest(
            targetedCGImage: currentBand.image,
            options: [:]
        )
        let handler = VNImageRequestHandler(cgImage: referenceBand.image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return .rejected
        }

        guard let observation = request.results?.first else {
            return .rejected
        }
        let dy = Int((-observation.alignmentTransform.ty).rounded())

        // 向下滚动时内容向上移动，Vision 返回负 ty。dy ≤ 0 说明没往下滚
        //（向上滚动、光标闪烁或画面变化），不推进拼接基准。
        guard dy > 0 else {
            return .unchanged
        }

        // 要有足够的重叠区域；同时避免单次跳跃太大造成中间内容不可恢复。
        guard dy < currentBand.height,
              dy <= current.height / 2
        else {
            return .rejected
        }

        guard matchesAfterShift(
            current: currentBand,
            reference: referenceBand,
            dy: dy
        ) else {
            return .rejected
        }

        return .shift(dy)
    }

    private struct ComparisonBand {
        let image: CGImage
        let width: Int
        let height: Int
        let stride: Int
        let pixels: Data
    }

    private static func comparisonBand(_ image: CGImage) -> ComparisonBand? {
        let width = image.width
        let height = image.height
        guard width >= 16, height >= 24 else { return nil }

        var top = Int(CGFloat(height) * bandTopRatio)
        var bottom = Int(CGFloat(height) * bandBottomRatio)
        if height - top - bottom < 24 {
            top = 0
            bottom = 0
        }
        let bandHeight = height - top - bottom
        guard bandHeight >= 16 else { return nil }

        let cropRect = CGRect(
            x: 0,
            y: CGFloat(top),
            width: CGFloat(width),
            height: CGFloat(bandHeight)
        )
        guard let cropped = image.cropping(to: cropRect) else { return nil }

        let bandWidth = min(width, comparisonMaxWidth)
        guard let context = CGContext(
            data: nil,
            width: bandWidth,
            height: bandHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(
            cropped,
            in: CGRect(x: 0, y: 0, width: CGFloat(bandWidth), height: CGFloat(bandHeight))
        )

        guard let bandImage = context.makeImage(),
              let bytes = context.data
        else {
            return nil
        }
        let stride = context.bytesPerRow
        let pixels = Data(bytes: bytes, count: stride * bandHeight)
        return ComparisonBand(
            image: bandImage,
            width: bandWidth,
            height: bandHeight,
            stride: stride,
            pixels: pixels
        )
    }

    private static func matchesAfterShift(
        current: ComparisonBand,
        reference: ComparisonBand,
        dy: Int
    ) -> Bool {
        let overlapRows = current.height - dy
        guard overlapRows > 0 else { return false }

        var sum = 0
        var count = 0
        var y = 0
        while y < overlapRows {
            let currentRow = y * current.stride
            let referenceRow = (y + dy) * reference.stride
            var x = 0
            while x < current.width {
                sum += abs(
                    Int(current.pixels[currentRow + x])
                        - Int(reference.pixels[referenceRow + x])
                )
                count += 1
                x += 4
            }
            y += 4
        }

        guard count > 0 else { return false }
        let mae = Double(sum) / Double(count)
        return mae < maeThreshold
    }
}

nonisolated enum LongScreenshotAddResult: Equatable {
    case baseline
    case appended(rows: Int)
    case unchanged
    case rejected
    case reset
    case limitReached
}

/// 长截图的增量拼接器。只在单条后台流水线里使用，不做跨线程共享。
nonisolated final class LongScreenshotAssembler {
    private static let resetAfterRejectedFrames = 6

    private(set) var baseline: CGImage?
    private var strips: [CGImage] = []
    private var referenceFrame: CGImage?
    private var lastAcceptedDy = 0
    private var consecutiveRejections = 0
    private var totalPixels = 0

    private(set) var totalHeight = 0
    private(set) var acceptedShiftCount = 0
    private(set) var hadGap = false
    let maxTotalPixels: Int

    init(maxTotalPixels: Int = 60_000_000) {
        self.maxTotalPixels = maxTotalPixels
    }

    var didScroll: Bool { acceptedShiftCount > 0 }

    func add(_ frame: CGImage) -> LongScreenshotAddResult {
        if baseline == nil {
            baseline = frame
            referenceFrame = frame
            totalHeight = frame.height
            totalPixels = frame.width * frame.height
            return .baseline
        }

        guard let referenceFrame,
              let baseline,
              frame.width == baseline.width,
              frame.height == baseline.height
        else {
            return .rejected
        }

        switch LongScreenshotShiftEstimator.estimateShift(
            current: frame,
            reference: referenceFrame
        ) {
        case .unchanged:
            consecutiveRejections = 0
            return .unchanged

        case .rejected:
            consecutiveRejections += 1
            if consecutiveRejections >= Self.resetAfterRejectedFrames {
                // 已连续拿不到可靠重叠：承认这一段无法恢复，以当前帧重新开始。
                self.referenceFrame = frame
                lastAcceptedDy = 0
                consecutiveRejections = 0
                hadGap = true
                return .reset
            }
            return .rejected

        case .shift(let dy):
            if lastAcceptedDy > 0, abs(dy - lastAcceptedDy) > baseline.height / 2 {
                consecutiveRejections += 1
                return .rejected
            }

            let nextHeight = totalHeight + dy
            guard nextHeight <= baseline.height * 1000,
                  baseline.width * nextHeight <= maxTotalPixels
            else {
                return .limitReached
            }
            guard let strip = Self.makeBottomStrip(from: frame, rows: dy) else {
                consecutiveRejections += 1
                return .rejected
            }

            strips.append(strip)
            totalHeight = nextHeight
            totalPixels = baseline.width * nextHeight
            self.referenceFrame = frame
            lastAcceptedDy = dy
            consecutiveRejections = 0
            acceptedShiftCount += 1
            return .appended(rows: dy)
        }
    }

    func finish() throws -> CGImage {
        guard let baseline else {
            throw LongScreenshotError.noFrames
        }
        guard !strips.isEmpty else {
            return baseline
        }

        guard let context = CGContext(
            data: nil,
            width: baseline.width,
            height: totalHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)
                ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw LongScreenshotError.tooLarge
        }
        context.interpolationQuality = .high

        let width = CGFloat(baseline.width)
        var y = totalHeight - baseline.height
        context.draw(
            baseline,
            in: CGRect(x: 0, y: CGFloat(y), width: width, height: CGFloat(baseline.height))
        )
        for strip in strips {
            y -= strip.height
            context.draw(
                strip,
                in: CGRect(x: 0, y: CGFloat(y), width: width, height: CGFloat(strip.height))
            )
        }

        guard let image = context.makeImage() else {
            throw LongScreenshotError.composeFailed
        }
        return image
    }

    /// 抓取过程中的实时画面：把当前已经拼出来的整张长图按比例缩进给定尺寸。
    func makePreview(maxWidth: CGFloat, maxHeight: CGFloat) -> CGImage? {
        guard let baseline, totalHeight > 0 else { return nil }

        let widthLimit = max(1, maxWidth)
        let heightLimit = max(1, maxHeight)
        let scale = min(
            1,
            widthLimit / CGFloat(baseline.width),
            heightLimit / CGFloat(totalHeight)
        )

        let targetWidth = max(1, Int((CGFloat(baseline.width) * scale).rounded()))
        let targetHeight = max(1, Int((CGFloat(totalHeight) * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)
                ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.interpolationQuality = .high

        var y = totalHeight - baseline.height
        context.draw(
            baseline,
            in: CGRect(
                x: 0,
                y: CGFloat(y) * scale,
                width: CGFloat(baseline.width) * scale,
                height: CGFloat(baseline.height) * scale
            )
        )
        for strip in strips {
            y -= strip.height
            context.draw(
                strip,
                in: CGRect(
                    x: 0,
                    y: CGFloat(y) * scale,
                    width: CGFloat(strip.width) * scale,
                    height: CGFloat(strip.height) * scale
                )
            )
        }
        return context.makeImage()
    }

    private static func makeBottomStrip(from image: CGImage, rows: Int) -> CGImage? {
        guard rows > 0, rows < image.height else { return nil }
        let cropRect = CGRect(
            x: 0,
            y: image.height - rows,
            width: image.width,
            height: rows
        )
        guard let cropped = image.cropping(to: cropRect),
              let context = CGContext(
                data: nil,
                width: image.width,
                height: rows,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)
                    ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return nil
        }
        context.draw(
            cropped,
            in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(rows))
        )
        return context.makeImage()
    }
}

nonisolated enum LongScreenshotImageOutput {
    static func pngData(for image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return data as Data
    }

    /// 给结果窗口用的滚动预览：不放大，并给高度设上限，避免预览本身吃掉过多内存。
    static func previewImage(
        from image: CGImage,
        maxWidth: CGFloat = 520,
        maxHeight: CGFloat = 8000
    ) -> CGImage? {
        let scale = min(
            1,
            maxWidth / CGFloat(image.width),
            maxHeight / CGFloat(image.height)
        )
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: image.colorSpace
                ?? CGColorSpace(name: CGColorSpace.sRGB)
                ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(
            image,
            in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        )
        return context.makeImage()
    }
}

nonisolated enum LongScreenshotError: LocalizedError, Equatable, Sendable {
    case noFrames
    case tooLarge
    case composeFailed
    case cancelled
    case captureFailed
    case noDisplay

    var errorDescription: String? {
        switch self {
        case .noFrames:
            return "还没有截到画面"
        case .tooLarge:
            return "长截图太长了，已停止采集"
        case .composeFailed:
            return "长截图合成失败"
        case .cancelled:
            return "已取消长截图"
        case .captureFailed:
            return "长截图采集失败"
        case .noDisplay:
            return "找不到选中的显示器"
        }
    }
}
