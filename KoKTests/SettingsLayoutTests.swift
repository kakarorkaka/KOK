import AppKit
import SwiftUI
import XCTest
import os

@MainActor
final class SettingsLayoutTests: XCTestCase {
    // 与 DesignContrastTests 一致，避免 XCTest 释放离屏 host 时的 isolated deinit 问题。
    private static var retainedHosts: [NSView] = []

    func testBodyColumnStaysCenteredForShortAndLongContent() throws {
        for width: CGFloat in [896, 776] {
            let short = try measure(width: width, height: 60)
            let long = try measure(width: width, height: 1200)
            XCTAssertGreaterThan(long.height, 600)
            for frame in [short, long] {
                XCTAssertEqual(frame.midX, width / 2, accuracy: 1)
                XCTAssertEqual(frame.width, min(width, KOKSettings.contentMaxWidth) - 2 * KOKSettings.pagePadding, accuracy: 1)
            }
            XCTAssertEqual(short.minX, long.minX, accuracy: 1)
            XCTAssertEqual(short.maxX, long.maxX, accuracy: 1)
        }
    }

    private func measure(width: CGFloat, height: CGFloat) throws -> CGRect {
        let latest = OSAllocatedUnfairLock(initialState: CGRect.null)
        let page = SettingsPage("样例") {
            Color.clear.frame(height: height)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("page")) } action: { rect in
                    latest.withLock { $0 = rect }
                }
        }
        .frame(width: width, height: 600)
        .coordinateSpace(.named("page"))
        let host = NSHostingView(rootView: page)
        Self.retainedHosts.append(host)
        host.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        host.layoutSubtreeIfNeeded()
        // 只改测试宿主中的滚动视图，不改系统偏好。
        let scroll = try XCTUnwrap(scrollView(in: host))
        scroll.autohidesScrollers = false
        scroll.hasVerticalScroller = height > 600
        scroll.scrollerStyle = .legacy
        scroll.tile()
        var previous = CGRect.null
        for _ in 0..<50 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            host.layoutSubtreeIfNeeded()
            let frame = latest.withLock { $0 }
            if frame == previous, frame.width > 0, frame.height == height,
               height < 600 || scroll.contentSize.width < width - 1 {
                return frame
            }
            previous = frame
        }
        XCTFail("正文未稳定或长页滚动条未占宽：\(previous)，视口 \(scroll.contentSize)")
        return previous
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = scrollView(in: child) { return scroll }
        }
        return nil
    }
}
