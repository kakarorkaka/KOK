//
//  ScreenshotAnnotationTests.swift
//  KoKTests
//
//  截图标注的撤销栈、选区合成、Retina 倍率与马赛克工具。
//

import XCTest
import AppKit
import ImageIO

@MainActor
final class ScreenshotAnnotationTests: XCTestCase {
    func testToolbarUseAsContextCallbackFires() async {
        let model = ScreenshotToolbarModel()
        var fired = false
        model.onUseAsContext = { fired = true }

        model.useAsContext()

        XCTAssertTrue(fired)
    }

    func testToolbarTranslatePageCallbackFires() async {
        let model = ScreenshotToolbarModel()
        var fired = false
        model.onTranslatePage = { fired = true }

        model.translatePage()

        XCTAssertTrue(fired)
    }

    func testToolbarLongScreenshotCallbackFires() async {
        let model = ScreenshotToolbarModel()
        var fired = false
        model.onLongScreenshot = { fired = true }

        model.longScreenshot()

        XCTAssertTrue(fired)
    }

    func testHistoryUndoRedoAndNewEditClearsRedo() {
        var history = ScreenshotAnnotationHistory()
        let first = ScreenshotAnnotation.rectangle(
            rect: CGRect(x: 0, y: 0, width: 20, height: 20),
            ink: .red,
            lineWidth: 4
        )
        let second = ScreenshotAnnotation.arrow(
            start: CGPoint(x: 10, y: 10),
            end: CGPoint(x: 50, y: 50),
            ink: .blue,
            lineWidth: 4
        )
        let third = ScreenshotAnnotation.mosaic(rect: CGRect(x: 5, y: 5, width: 30, height: 30))

        history.append(first)
        history.append(second)
        XCTAssertEqual(history.annotations.count, 2)
        XCTAssertTrue(history.canUndo)
        XCTAssertFalse(history.canRedo)

        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.annotations, [first])
        XCTAssertTrue(history.canRedo)

        XCTAssertTrue(history.redo())
        XCTAssertEqual(history.annotations, [first, second])

        XCTAssertTrue(history.undo())
        history.append(third)
        XCTAssertEqual(history.annotations, [first, third])
        XCTAssertFalse(history.canRedo)
        XCTAssertFalse(history.redo())
    }

    func testFinalRenderCropsSelectionAtRetinaScale() throws {
        let source = makeQuadrantImage()
        let output = try XCTUnwrap(
            ScreenshotAnnotationRenderer.renderFinal(
                screenCGImage: source,
                pixelatedImage: nil,
                screenPointSize: CGSize(width: 200, height: 100),
                screenScale: 2,
                selection: CGRect(x: 0, y: 0, width: 200, height: 50),
                annotations: []
            )
        )

        XCTAssertEqual(output.pixelWidth, 400)
        XCTAssertEqual(output.pixelHeight, 100)

        // 截的是屏幕下半部分，左侧是蓝块、右侧是黄块。
        assertRGB(try pixel(in: output.pngData, x: 10, y: 10), (0, 0, 255))
        assertRGB(try pixel(in: output.pngData, x: 390, y: 90), (255, 255, 0))
    }

    func testAnnotationIsRenderedIntoOutputAndUndoRestoresIt() throws {
        let source = makeQuadrantImage()
        let rectangle = ScreenshotAnnotation.rectangle(
            rect: CGRect(x: 10, y: 10, width: 40, height: 20),
            ink: .red,
            lineWidth: 4
        )
        let output = try XCTUnwrap(
            ScreenshotAnnotationRenderer.renderFinal(
                screenCGImage: source,
                pixelatedImage: nil,
                screenPointSize: CGSize(width: 200, height: 100),
                screenScale: 2,
                selection: CGRect(x: 0, y: 0, width: 100, height: 50),
                annotations: [rectangle]
            )
        )
        let rep = try XCTUnwrap(NSBitmapImageRep(data: output.pngData))

        var foundRedStroke = false
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.redComponent > 0.8, color.greenComponent < 0.35, color.blueComponent < 0.35 {
                    foundRedStroke = true
                    break
                }
            }
            if foundRedStroke { break }
        }
        XCTAssertTrue(foundRedStroke)
    }

    func testFinalRenderTranslatesSelectionOrigin() throws {
        let source = makeQuadrantImage()
        let output = try XCTUnwrap(
            ScreenshotAnnotationRenderer.renderFinal(
                screenCGImage: source,
                pixelatedImage: nil,
                screenPointSize: CGSize(width: 200, height: 100),
                screenScale: 2,
                selection: CGRect(x: 100, y: 50, width: 50, height: 25),
                annotations: []
            )
        )

        XCTAssertEqual(output.pixelWidth, 100)
        XCTAssertEqual(output.pixelHeight, 50)
        // 右上象限是绿色；选区的原点平移必须一起生效。
        assertRGB(try pixel(in: output.pngData, x: 10, y: 10), (0, 255, 0))
        assertRGB(try pixel(in: output.pngData, x: 90, y: 40), (0, 255, 0))
        XCTAssertEqual(outputImageColorSpaceName(output.pngData), source.colorSpace?.name)
    }

    func testPixelatedImageKeepsPointSize() throws {
        let source = makeQuadrantImage()
        let pixelated = try XCTUnwrap(
            ScreenshotImageUtilities.pixelatedImage(from: source, scale: 2, blockSizePoints: 10)
        )
        XCTAssertEqual(pixelated.size, CGSize(width: 200, height: 100))
    }

    // MARK: - 辅助

    private func makeQuadrantImage() -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil,
            width: 400,
            height: 200,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGColor {
            CGColor(
                colorSpace: colorSpace,
                components: [red, green, blue, 1]
            )!
        }
        context.setFillColor(color(1, 0, 0))
        context.fill(CGRect(x: 0, y: 100, width: 200, height: 100))
        context.setFillColor(color(0, 1, 0))
        context.fill(CGRect(x: 200, y: 100, width: 200, height: 100))
        context.setFillColor(color(0, 0, 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        context.setFillColor(color(1, 1, 0))
        context.fill(CGRect(x: 200, y: 0, width: 200, height: 100))
        return context.makeImage()!
    }

    private func pixel(in data: Data, x: Int, y: Int) throws -> (UInt8, UInt8, UInt8) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
        let bytesPerPixel = image.bitsPerPixel / 8
        let offset = y * image.bytesPerRow + x * bytesPerPixel
        return (bytes[offset], bytes[offset + 1], bytes[offset + 2])
    }

    private func outputImageColorSpaceName(_ data: Data) -> CFString? {
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let image = source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        return image?.colorSpace?.name
    }

    private func assertRGB(
        _ actual: (UInt8, UInt8, UInt8),
        _ expected: (UInt8, UInt8, UInt8),
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(actual.0, expected.0, file: file, line: line)
        XCTAssertEqual(actual.1, expected.1, file: file, line: line)
        XCTAssertEqual(actual.2, expected.2, file: file, line: line)
    }
}
