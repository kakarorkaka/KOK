import AppKit
import XCTest

@MainActor
final class WebIconTests: XCTestCase {
    private let window = CGRect(x: -640, y: 20, width: 610, height: 420)
    private let sample = CGRect(x: -410, y: 90, width: 120, height: 120)

    private func render(_ shapes: [(CGRect, NSColor)], scale: Int = 2, background: NSColor = .white) throws -> CGImage {
        let size = 120 * scale
        let context = try XCTUnwrap(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(background.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.translateBy(x: 0, y: CGFloat(size))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        for (rect, color) in shapes {
            context.setFillColor(color.cgColor)
            context.fill(rect)
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func logo(_ rect: CGRect) -> [(CGRect, NSColor)] {
        let parts = rect.divided(atDistance: rect.width / 2, from: .minXEdge)
        return [(parts.slice, .blue), (parts.remainder, .magenta)]
    }

    func testOnlyIsolatedGraphicLinksAndPrivateUseIconLabelsAreEligible() async throws {
        let rect = CGRect(x: 123, y: 78, width: 32, height: 33)
        XCTAssertTrue(WebIcon.isGraphicLink(title: "\u{f11a}", childCount: 1, size: rect.size))
        XCTAssertTrue(WebIcon.isGraphicLink(title: "", childCount: 0, size: .init(width: 145, height: 52)))
        XCTAssertFalse(WebIcon.isGraphicLink(title: "", childCount: 2, size: rect.size))
        XCTAssertFalse(WebIcon.isGraphicLink(title: "\u{f11a}", childCount: 1, size: .init(width: 90, height: 36)))
        for text in ["中", "A", " ", "\u{f11a} 分享"] {
            XCTAssertFalse(WebIcon.isGraphicLink(title: text, childCount: 1, size: rect.size))
        }
        XCTAssertEqual(WebIcon.glyphBounds(rect), CGRect(x: 123, y: 78, width: 32, height: 32))
        XCTAssertFalse(WebIcon.hasGraphic(try render([], background: .blue)))
        XCTAssertTrue(WebIcon.hasGraphic(try render([(CGRect(x: 21, y: 21, width: 76, height: 76), .white)], background: .blue)))
    }

    func testSmallSemanticImageSizesAndEdgeClipping() async throws {
        for size: CGFloat in [12, 16, 20, 24, 28, 32, 36, 48, 56] {
            let rect = CGRect(x: -400, y: 100, width: size, height: size)
            let point = CGPoint(x: rect.midX, y: rect.midY)
            XCTAssertEqual(ImageHit.bounded(rect, at: point, in: window, viewport: sample), rect)
            XCTAssertNil(ImageHit.bounded(rect, at: .init(x: rect.maxX, y: rect.midY), in: window, viewport: sample))
        }
        let p = CGPoint(x: -398, y: 102)
        for rect in [CGRect(x: -400, y: 100, width: 8, height: 8),
                     CGRect(x: -400, y: 100, width: 16, height: 140),
                     CGRect(x: -400, y: 100, width: 300, height: 46)] {
            XCTAssertNil(ImageHit.bounded(rect, at: p, in: window, viewport: nil))
        }
        let strip = CGRect(x: -400, y: 100, width: 19, height: 98)
        XCTAssertNil(ImageHit.bounded(sample, at: p, in: window, viewport: strip))
        XCTAssertNil(ImageHit.bounded(CGRect(x: -400, y: 100, width: 36, height: 36),
                                      at: p, in: window, viewport: strip))
    }

    func testSearchNeverExtendsBeyondWebAreaOrWindow() async throws {
        let page = CGRect(x: -725, y: 44, width: 140, height: 400)
        let p = CGPoint(x: -632.2, y: 49.9)
        let area = try XCTUnwrap(WebIcon.searchArea(at: p, in: window, viewport: page))
        XCTAssertTrue(window.contains(area))
        XCTAssertTrue(page.contains(area))
        XCTAssertTrue(area.contains(p))
        XCTAssertLessThanOrEqual(area.width, 120)
        XCTAssertLessThanOrEqual(area.height, 120)
        XCTAssertNil(WebIcon.searchArea(at: .zero, in: window, viewport: page))
        XCTAssertNil(WebIcon.searchArea(at: p, in: window, viewport: .zero))
    }

    func testSelectOnlyLogoUnderPointerAtNativeResolution() async throws {
        let hit = ImageHit(rect: sample, window: window, kind: .pageIcon)
        let logoRect = CGRect(x: 14, y: 24, width: 28, height: 28)
        let other = CGRect(x: 65, y: 46, width: 32, height: 32)
        let origin = sample.origin
        let shapes = logo(logoRect) + logo(other) + [(CGRect(x: 48, y: 27, width: 9, height: 14), NSColor.black)]
        for scale in [1, 2] {
            for background: NSColor in [.white, .black] {
                let image = try render(shapes, scale: scale, background: background)
                for rect in [logoRect, other] {
                    let expected = rect.offsetBy(dx: origin.x, dy: origin.y)
                    let point = CGPoint(x: expected.minX + 4, y: expected.maxY - 3)
                    let result = try XCTUnwrap(hit.selectedImage(image, in: sample, at: point))
                    XCTAssertEqual(result.rect, expected)
                    XCTAssertEqual(result.image.width, Int(rect.width) * scale)
                    XCTAssertEqual(result.image.height, Int(rect.height) * scale)
                }
                XCTAssertNil(hit.selectedImage(image, in: sample, at: .init(x: origin.x + 49, y: origin.y + 33)))
                XCTAssertNil(hit.selectedImage(image, in: sample, at: .init(x: origin.x + 43, y: origin.y + 28)))
            }
        }
    }

    func testNeverAttachSearchAreaOnBlankTextKeycapClippedOrAmbiguousGraphics() async throws {
        let hit = ImageHit(rect: sample, window: window, kind: .pageIcon)
        let rect = CGRect(x: 42, y: 42, width: 36, height: 36)
        let p = CGPoint(x: sample.midX, y: sample.midY)
        let cases: [[(CGRect, NSColor)]] = [
            [], [(rect, .black)], [(rect, .systemBlue), (rect.insetBy(dx: 14, dy: 8), .white)],
            logo(CGRect(x: 0, y: 0, width: 120, height: 120)),
            logo(CGRect(x: 0, y: 15, width: 64, height: 64)),
            logo(rect) + [(CGRect(x: 79, y: 48, width: 10, height: 14), .black)],
            logo(CGRect(x: 30, y: 52, width: 56, height: 16))
        ]
        for shapes in cases {
            let image = try render(shapes)
            XCTAssertNil(hit.selectedImage(image, in: sample, at: p))
        }
        let outside = try render(logo(rect))
        XCTAssertNil(hit.selectedImage(outside, in: window, at: p))
        XCTAssertNil(hit.selectedImage(outside, in: sample, at: .zero))
        XCTAssertNil(WebIcon.crop(outside, in: window, at: p))
    }

    func testIsolatedLineIconIsAllowedOnlyOnBarePageAndWithAQuietMargin() async throws {
        let page = ImageHit(rect: sample, window: window, kind: .pageIcon)
        let button = ImageHit(rect: sample, window: window, kind: .colorIcon)
        let point = CGPoint(x: sample.midX, y: sample.midY)
        let rect = CGRect(x: 50, y: 50, width: 20, height: 20)
        for dark in [true, false] {
            let ink = dark ? NSColor.white : .black
            let fill = dark ? NSColor.black : .white
            let outline = [(rect, ink), (rect.insetBy(dx: 2, dy: 2), fill)]
            let image = try render(outline, background: fill)
            let result = try XCTUnwrap(page.selectedImage(image, in: sample, at: point))
            XCTAssertEqual(result.rect, rect.offsetBy(dx: sample.minX, dy: sample.minY))
            XCTAssertNil(button.selectedImage(image, in: sample, at: point))
            let crowded = try render(outline + [(rect.offsetBy(dx: 24, dy: 0), ink)], background: fill)
            XCTAssertNil(page.selectedImage(crowded, in: sample, at: point))
        }
    }

    func testHoverUsesLivePointEvenWhenOnlyAFewPointsFromOldClick() async throws {
        let old = PointedSelection.Click(pid: 3, windowID: 8, point: .init(x: 25, y: 35), right: false, time: 1)
        let current = PointedSelection.Click(pid: 3, windowID: 8, point: .init(x: 28, y: 35),
                                             right: false, time: 2, hover: true)
        let request = PointedSelection.Request(version: 1, revision: 0, click: old, pointer: current, dragged: false)
        XCTAssertEqual(request.targets, [current])
    }
}
