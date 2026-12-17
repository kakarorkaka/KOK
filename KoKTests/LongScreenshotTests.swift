//
//  LongScreenshotTests.swift
//  KoKTests
//
//  长截图的核心：配准方向/像素单位与增量拼接高度。
//

import XCTest
import CoreGraphics

@MainActor
final class LongScreenshotTests: XCTestCase {
    func testEstimatorFindsKnownDownwardShift() throws {
        let tall = makeTallImage()
        let height = 300

        for expected in [10, 40, 90] {
            let first = try XCTUnwrap(
                tall.cropping(to: CGRect(x: 0, y: 0, width: 300, height: height))
            )
            let second = try XCTUnwrap(
                tall.cropping(to: CGRect(x: 0, y: expected, width: 300, height: height))
            )

            XCTAssertEqual(
                LongScreenshotShiftEstimator.estimateShift(current: second, reference: first),
                .shift(expected),
                "向下的位移应按原始像素行返回"
            )
        }
    }

    func testEstimatorTreatsSameFrameAsUnchanged() throws {
        let tall = makeTallImage()
        let frame = try XCTUnwrap(
            tall.cropping(to: CGRect(x: 0, y: 0, width: 300, height: 300))
        )

        XCTAssertEqual(
            LongScreenshotShiftEstimator.estimateShift(current: frame, reference: frame),
            .unchanged
        )
    }

    func testAssemblerAppendsOnlyNewBottomRows() throws {
        let tall = makeTallImage()
        let assembler = LongScreenshotAssembler()

        for offset in [0, 40, 80, 120] {
            let frame = try XCTUnwrap(
                tall.cropping(to: CGRect(x: 0, y: offset, width: 300, height: 300))
            )
            _ = assembler.add(frame)
        }

        XCTAssertEqual(assembler.acceptedShiftCount, 3)
        XCTAssertEqual(assembler.totalHeight, 420)
        XCTAssertTrue(assembler.didScroll)
        XCTAssertFalse(assembler.hadGap)

        let image = try assembler.finish()
        XCTAssertEqual(image.width, 300)
        XCTAssertEqual(image.height, 420)
    }

    func testAssemblerWithoutScrollReturnsBaseline() throws {
        let tall = makeTallImage()
        let assembler = LongScreenshotAssembler()
        let frame = try XCTUnwrap(
            tall.cropping(to: CGRect(x: 0, y: 0, width: 300, height: 300))
        )

        _ = assembler.add(frame)
        let image = try assembler.finish()

        XCTAssertEqual(image.width, 300)
        XCTAssertEqual(image.height, 300)
        XCTAssertFalse(assembler.didScroll)
    }

    func testFinishWithoutAnyFrameThrows() {
        let assembler = LongScreenshotAssembler()
        XCTAssertThrowsError(try assembler.finish()) { error in
            XCTAssertEqual(error as? LongScreenshotError, .noFrames)
        }
    }

    func testPreviewFitsWholeImageWithinRequestedBounds() throws {
        let tall = makeTallImage()
        let assembler = LongScreenshotAssembler()
        for offset in [0, 40, 80, 120] {
            let frame = try XCTUnwrap(
                tall.cropping(to: CGRect(x: 0, y: offset, width: 300, height: 300))
            )
            _ = assembler.add(frame)
        }

        let preview = try XCTUnwrap(
            assembler.makePreview(maxWidth: 150, maxHeight: 100)
        )

        XCTAssertLessThanOrEqual(preview.width, 150)
        XCTAssertEqual(preview.height, 100)
        let expectedWidth = Int((CGFloat(300) * (100.0 / 420.0)).rounded())
        XCTAssertEqual(preview.width, expectedWidth)
    }

    func testPreviewShowsWholeImageWhenItFits() throws {
        let tall = makeTallImage()
        let assembler = LongScreenshotAssembler()
        let frame = try XCTUnwrap(
            tall.cropping(to: CGRect(x: 0, y: 0, width: 300, height: 300))
        )
        _ = assembler.add(frame)

        let preview = try XCTUnwrap(
            assembler.makePreview(maxWidth: 300, maxHeight: 600)
        )

        XCTAssertEqual(preview.width, 300)
        XCTAssertEqual(preview.height, 300)
    }

    // MARK: - 辅助

    /// 一张非周期纹理的长图；裁出两块重叠窗口，验证 Vision 配准是否能还原位移。
    private func makeTallImage() -> CGImage {
        let width = 300
        let height = 900
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!

        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        var state: UInt64 = 0x9E3779B97F4A7C15
        func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }

        for y in stride(from: 0, to: height, by: 5) {
            for _ in 0..<3 {
                let x = Int(next() % UInt64(width))
                let w = Int(next() % 110) + 12
                let h = Int(next() % 9) + 2
                let gray = CGFloat(next() % 170) / 255.0
                context.setFillColor(CGColor(gray: gray, alpha: 1))
                context.fill(CGRect(x: x, y: y, width: min(w, width - x), height: h))
            }
        }

        return context.makeImage()!
    }
}
