import CoreGraphics
import XCTest

@MainActor
final class WebPictureTests: XCTestCase {
    private let page = CGRect(x: -950, y: 20, width: 900, height: 660)
    private let photo = CGRect(x: -800, y: 55, width: 270, height: 170)
    private var area: CGRect { photo.insetBy(dx: -3, dy: -3) }
    private var point: CGPoint { CGPoint(x: photo.midX, y: photo.midY) }

    func testContainerMustBeBoundedInsidePageAndUnderPointer() async {
        XCTAssertEqual(WebPicture.candidate(photo, at: point, in: page), photo)
        for candidate in [
            page.insetBy(dx: 8, dy: 8), photo.offsetBy(dx: 0, dy: -33),
            photo.offsetBy(dx: 310, dy: 0), photo.insetBy(dx: 0, dy: 56),
            CGRect(x: -920, y: 80, width: 710, height: 80),
        ] {
            XCTAssertNil(WebPicture.candidate(candidate, at: point, in: page))
        }
    }

    private func render(_ scale: Int, draw: (CGContext, CGRect) -> Void) throws -> CGImage {
        let w = Int(area.width) * scale
        let h = Int(area.height) * scale
        let ctx = try XCTUnwrap(
            CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(origin: .zero, size: area.size))
        draw(ctx, CGRect(origin: CGPoint(x: 3, y: 3), size: photo.size))
        return try XCTUnwrap(ctx.makeImage())
    }

    func testOnlyValidatedPhotoIsAttachedAtNativeResolution() async throws {
        let hit = ImageHit(rect: area, window: page, kind: .webPicture(photo))
        for scale in [1, 2] {
            let image = try render(scale) { ctx, rect in
                for y in 0..<10 {
                    for x in 0..<10 {
                        ctx.setFillColor(red: CGFloat(x) / 12, green: CGFloat(y) / 12, blue: 0.3, alpha: 1)
                        ctx.fill(CGRect(x: 3 + x * 27, y: 3 + y * 17, width: 27, height: 17))
                    }
                }
            }
            let selected = try XCTUnwrap(hit.selectedImage(image, in: area, at: point))
            XCTAssertEqual(selected.image.width, scale * 270)
            XCTAssertEqual(selected.image.height, scale * 170)
            XCTAssertEqual(selected.rect, photo)
            XCTAssertNil(hit.selectedImage(image, in: photo, at: point))
            XCTAssertNil(hit.selectedImage(image, in: area, at: area.origin))
        }
    }

    func testCenteredPhotoInsideParagraphExcludesHeaderAndSideMargins() async throws {
        let hit = ImageHit(rect: area, window: page, kind: .webPicture(photo))
        let visible = CGRect(x: photo.minX + 55, y: photo.minY + 20, width: 160, height: 150)
        for split in [false, true] {
            let image = try render(2) { ctx, _ in
                for y in 0..<10 {
                    for x in 0..<10 {
                        ctx.setFillColor(red: CGFloat(x) / 12, green: CGFloat(y) / 12, blue: 0.4, alpha: 1)
                        ctx.fill(CGRect(x: 58 + x * 16, y: 3 + y * 15, width: 16, height: 15))
                    }
                }
                if split {
                    ctx.setFillColor(gray: 1, alpha: 1)
                    ctx.fill(CGRect(x: 125, y: 3, width: 10, height: 150))
                }
            }
            let result = hit.selectedImage(image, in: area, at: point)
            if split {
                XCTAssertNil(result)
            } else {
                XCTAssertEqual(result?.rect, visible)
                XCTAssertEqual(result?.image.width, 320)
                XCTAssertEqual(result?.image.height, 300)
            }
            XCTAssertNil(hit.selectedImage(image, in: area, at: .init(x: photo.minX + 4, y: photo.midY)))
            XCTAssertNil(hit.selectedImage(image, in: area, at: .init(x: photo.midX, y: photo.minY + 4)))
        }
    }

    func testBarePageCropsOnlyTheBoundedPictureUnderPointer() async throws {
        let hit = ImageHit(rect: area, window: page, kind: .isolatedPhoto)
        let expected = CGRect(x: photo.minX + 55, y: photo.minY + 35, width: 160, height: 100)
        for scale in [1, 2] {
            let image = try render(scale) { ctx, _ in
                for y in 0..<10 {
                    for x in 0..<10 {
                        ctx.setFillColor(red: CGFloat(x) / 12, green: CGFloat(y) / 12, blue: 0.4, alpha: 1)
                        ctx.fill(CGRect(x: 58 + x * 16, y: 38 + y * 10, width: 16, height: 10))
                    }
                }
                ctx.setFillColor(gray: 0.1, alpha: 1)
                ctx.fill(CGRect(x: 64, y: 15, width: 146, height: 10))
            }
            for dx: CGFloat in [-55, 0, 55] {
                let location = CGPoint(x: point.x + dx, y: point.y)
                let crop = try XCTUnwrap(hit.selectedImage(image, in: area, at: location))
                XCTAssertEqual(crop.rect, expected)
                XCTAssertEqual(crop.image.width, 160 * scale)
                XCTAssertEqual(crop.image.height, 100 * scale)
            }
            for offset in [CGPoint(x: 0, y: 66), CGPoint(x: -84, y: 0), CGPoint(x: 93, y: 0)] {
                XCTAssertNil(
                    hit.selectedImage(image, in: area, at: CGPoint(x: point.x + offset.x, y: point.y + offset.y)))
            }
            XCTAssertNil(hit.selectedImage(image, in: photo, at: point))
        }
    }

    func testBarePageRejectsFillsClippingAndAmbiguousRegions() async throws {
        let bounded = try XCTUnwrap(WebPicture.searchArea(at: point, in: page))
        XCTAssertTrue(page.contains(bounded))
        XCTAssertLessThanOrEqual(bounded.width, 448)
        XCTAssertLessThanOrEqual(bounded.height, 320)
        XCTAssertNil(WebPicture.searchArea(at: point, in: photo))
        XCTAssertNil(WebPicture.searchArea(at: .zero, in: page))
        let hit = ImageHit(rect: area, window: page, kind: .isolatedPhoto)
        for rect in [CGRect(x: 0, y: 40, width: 180, height: 108), CGRect(x: 62, y: 38, width: 160, height: 100)] {
            let image = try render(2) { ctx, _ in
                ctx.setFillColor(red: 0.1, green: 0.3, blue: 0.75, alpha: 1)
                ctx.fill(rect)
            }
            XCTAssertNil(hit.selectedImage(image, in: area, at: point))
            for corner in [
                area.origin, CGPoint(x: area.maxX - 1, y: area.maxY - 1), CGPoint(x: area.minX + 4, y: area.minY + 4),
            ] {
                XCTAssertNil(hit.selectedImage(image, in: area, at: corner))
            }
        }
    }

    func testNativeControlDoesNotExtractArbitrarySmallIcon() async throws {
        let image = try render(2) { ctx, _ in
            ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 122, y: 72, width: 16, height: 32))
            ctx.setFillColor(red: 1, green: 0, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 138, y: 72, width: 16, height: 32))
        }
        let native = ImageHit(rect: area, window: page, kind: .controlPicture(photo))
        XCTAssertNil(native.selectedImage(image, in: area, at: point))
        let web = ImageHit(rect: area, window: page, kind: .webPicture(photo))
        XCTAssertNotNil(web.selectedImage(image, in: area, at: point))
    }

    func testRejectSolidControlsBorderedTextAndMissingEdge() async throws {
        let solid = try render(2) { ctx, rect in
            ctx.setFillColor(red: 0.1, green: 0.25, blue: 0.87, alpha: 1)
            ctx.fill(rect)
        }
        let text = try render(1) { ctx, rect in
            ctx.stroke(rect, width: 1)
            ctx.setFillColor(gray: 0.1, alpha: 1)
            for i in 0..<5 { ctx.fill(CGRect(x: 28, y: 42 + i * 22, width: 180, height: 9)) }
        }
        let clipped = try render(2) { ctx, rect in
            for i in 0..<10 {
                ctx.setFillColor(gray: CGFloat(i) / 12, alpha: 1)
                ctx.fill(CGRect(x: 3 + i * 27, y: 3, width: 27, height: 156))
            }
        }
        for image in [solid, text, clipped] {
            XCTAssertNil(WebPicture.crop(image, area: area, at: point, candidate: photo))
        }
    }
}
