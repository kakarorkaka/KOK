import AppKit
import XCTest

/// Only run with the local fixture selected in the browser. No key synthesis, system pasteboard, mic or network.
@MainActor
final class BrowserHoverIntegrationTests: XCTestCase {
    // ChatPanelController lives for the entire process in the app, including AppKit's delayed callbacks.
    private static var retainedPanel: ChatPanelController?
    /// Focus-independent readout of the named local fixture. Does not display a panel or change the active app.
    func testBrowserWindowCrops() async throws {
        guard ProcessInfo.processInfo.environment["KOK_HOVER_LAB"] == "window" else {
            throw XCTSkip("Opt in with KOK_HOVER_LAB=window and the local Chrome fixture selected")
        }
        _ = NSApplication.shared
        let app = try XCTUnwrap(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first)
        let active = try XCTUnwrap(NSWorkspace.shared.frontmostApplication)
        let browser = AXUIElementCreateApplication(app.processIdentifier)
        func attribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
            return value
        }
        func element(_ key: String) -> AXUIElement? {
            guard let ref = attribute(browser, key), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            return (ref as! AXUIElement)
        }
        let window = try XCTUnwrap(element(kAXFocusedWindowAttribute))
        let page = try XCTUnwrap(element(kAXFocusedUIElementAttribute))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let allowed = ["build/qa", "scripts/eval"].map {
            root.appendingPathComponent($0 + "/web-lab/index.html").standardizedFileURL.path
        }
        func valid() -> Bool {
            guard NSWorkspace.shared.frontmostApplication == active,
                let current = element(kAXFocusedWindowAttribute), CFEqual(current, window),
                let focused = element(kAXFocusedUIElementAttribute), CFEqual(focused, page),
                (attribute(page, kAXRoleAttribute) as? String) == "AXWebArea",
                (attribute(window, kAXTitleAttribute) as? String)?.contains("KoK Hover Lab 6A71") == true,
                let url = attribute(page, kAXURLAttribute) as? URL, url.isFileURL
            else { return false }
            return allowed.contains(url.standardizedFileURL.path)
        }
        guard valid(), AXIsProcessTrusted(), ScreenshotCapture.hasPermission else {
            XCTFail("Check the test page and permissions")
            return
        }
        func frame(_ node: AXUIElement) throws -> CGRect {
            var p = CGPoint.zero
            var size = CGSize.zero
            let origin = try XCTUnwrap(attribute(node, kAXPositionAttribute)) as! AXValue
            let dimensions = try XCTUnwrap(attribute(node, kAXSizeAttribute)) as! AXValue
            XCTAssertTrue(AXValueGetValue(origin, .cgPoint, &p))
            XCTAssertTrue(AXValueGetValue(dimensions, .cgSize, &size))
            return CGRect(origin: p, size: size)
        }
        let view = try frame(page)
        let bounds = try frame(window)
        let candidates =
            (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] ?? [])
            .compactMap { info -> CGWindowID? in
                guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app.processIdentifier,
                    (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                    let dict = info[kCGWindowBounds as String] as? NSDictionary,
                    let rect = CGRect(dictionaryRepresentation: dict), ImageHit.sameWindow(bounds, rect)
                else { return nil }
                return (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value
            }
        guard candidates.count == 1, let id = candidates.first else {
            XCTFail("Ambiguous Chrome window")
            return
        }
        let displayTop = try XCTUnwrap(NSScreen.screens.first).frame.maxY
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let engine = PointedSelection(copies: RecentImageCopy(board: board))
        let source: ImageHit.Source = app == active ? .foreground : .externalWeb
        let targets = [
            (171, 229), (475, 229), (779, 229), (171, 473), (475, 473), (779, 473), (54, 44), (200, 44), (60, 690),
            (327, 229),
        ]
        var samples: [TimeInterval] = []
        var previous = [Int: ImageAttachment]()
        for round in 0...2 {
            for index in [0, 5, 2, 4, 1, 6, 3, 7, 8, 9] {
                guard valid() else {
                    XCTFail("Browser changed")
                    return
                }
                let pos = targets[index]
                let dx = index < 5 ? [-80, 0, 80][round] : 0
                let p = CGPoint(x: view.minX + CGFloat(pos.0 + dx), y: view.minY + CGFloat(pos.1))
                guard view.contains(p) else {
                    XCTFail("Window too small")
                    return
                }
                let click = PointedSelection.Click(
                    pid: app.processIdentifier, windowID: id, point: p, right: false,
                    time: ProcessInfo.processInfo.systemUptime, hover: true)
                let request = PointedSelection.Request(
                    version: board.changeCount, revision: engine.revision, click: nil, pointer: click, dragged: false)
                let start = ProcessInfo.processInfo.systemUptime
                let result = await engine.readImage(request, active: active, source: source, caret: false, valid: valid)
                let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
                print("CROP", round, index, Int(ms), result?.image?.dimensionText ?? "-")
                if index < 7 {
                    samples.append(ms)
                    XCTAssertTrue(result?.needsImageReview == true)
                    let attached = try XCTUnwrap(result?.image)
                    let rect = try XCTUnwrap(result?.screenRect)
                    XCTAssertTrue(rect.contains(CGPoint(x: p.x, y: displayTop - p.y)))
                    if index < 5 {
                        XCTAssertEqual(rect.size, CGSize(width: 270, height: 170))
                    } else {
                        XCTAssertTrue((20...36).contains(rect.width) && (20...36).contains(rect.height))
                    }
                    if let earlier = previous[index] {
                        XCTAssertEqual(earlier == attached, true, "Picture changed unexpectedly")
                    } else {
                        XCTAssertFalse(previous.values.contains(attached))
                        previous[index] = attached
                    }
                } else {
                    XCTAssertNil(result)
                }
            }
        }
        print("Window crop median ms", Int(samples.sorted()[samples.count / 2]))
    }

    func testFrontBrowser() async throws {
        guard ProcessInfo.processInfo.environment["KOK_HOVER_LAB"] == "1" else {
            throw XCTSkip("Opt in with KOK_HOVER_LAB=1 and KoK Hover Lab in front")
        }
        _ = NSApplication.shared
        let app = try XCTUnwrap(NSWorkspace.shared.frontmostApplication)
        guard ["com.google.Chrome", "com.apple.Safari"].contains(app.bundleIdentifier ?? ""),
            AXIsProcessTrusted(), ScreenshotCapture.hasPermission
        else {
            XCTFail("Check foreground browser and permissions")
            return
        }
        let browser = AXUIElementCreateApplication(app.processIdentifier)
        func attribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
            return value
        }
        func fixtureWindow() -> AXUIElement? {
            guard NSWorkspace.shared.frontmostApplication == app,
                let window = attribute(browser, kAXFocusedWindowAttribute),
                CFGetTypeID(window) == AXUIElementGetTypeID()
            else { return nil }
            let ref = window as! AXUIElement
            guard (attribute(ref, kAXTitleAttribute) as? String)?.contains("KoK Hover Lab 6A71") == true else {
                return nil
            }
            return ref
        }
        let window = try XCTUnwrap(fixtureWindow())
        let front = try XCTUnwrap(attribute(browser, kAXFocusedUIElementAttribute)) as! AXUIElement
        var node = front
        for _ in 0..<20 {
            if (attribute(node, kAXRoleAttribute) as? String) == "AXWebArea" { break }
            guard let parent = attribute(node, kAXParentAttribute) else { break }
            node = parent as! AXUIElement
        }
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let allowed = ["build/qa", "scripts/eval"].map {
            repo.appendingPathComponent($0 + "/web-lab/index.html").standardizedFileURL.path
        }
        guard (attribute(node, kAXRoleAttribute) as? String) == "AXWebArea",
            let url = attribute(node, kAXURLAttribute) as? URL, url.isFileURL,
            allowed.contains(url.standardizedFileURL.path)
        else {
            XCTFail("Focus the local test page")
            return
        }
        var origin = CGPoint.zero
        let value = try XCTUnwrap(attribute(node, kAXPositionAttribute)) as! AXValue
        XCTAssertTrue(AXValueGetValue(value, .cgPoint, &origin))
        let top = try XCTUnwrap(NSScreen.screens.first).frame.maxY
        let board = NSPasteboard.withUniqueName()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: temp)
        }
        let model = ChatViewModel(
            resultStore: ResultStore(directory: temp),
            conversationStore: ConversationStore(directory: temp.appendingPathComponent("chat")),
            voice: VoiceFlowTests.FakeVoice())
        model.pasteboard = board
        var pointer = NSEvent.mouseLocation
        var simulatedCopies = 0
        let engine = PointedSelection(
            copies: RecentImageCopy(board: board), mouseLocation: { pointer },
            copySelection: { _ in
                simulatedCopies += 1
                return .init(failure: .timeout)
            })
        let panel = ChatPanelController(viewModel: model, voiceEscapeMonitor: VoiceEscapeMonitor(), selections: engine)
        Self.retainedPanel = panel
        panel.makePanel()
        panel.installContent(ChatView(viewModel: model))
        defer { panel.hideWindow() }
        let points = [
            (171, 229), (475, 229), (779, 229), (171, 473), (475, 473), (779, 473), (54, 44), (200, 44), (60, 690),
        ]
        for (i, pos) in points.enumerated() {
            guard let current = fixtureWindow(), CFEqual(current, window) else {
                XCTFail("Browser changed")
                return
            }
            pointer = CGPoint(x: origin.x + CGFloat(pos.0), y: top - origin.y - CGFloat(pos.1))
            let time = Date()
            let rawID = NSWindow.windowNumber(at: pointer, belowWindowWithWindowNumber: 0)
            print(
                "LAB target", i + 1, rawID, "panel", panel.panel?.windowNumber ?? -1, "resolves",
                PointedSelection.windowNumber(at: pointer))
            let target = try XCTUnwrap(engine.request(for: app).pointer)
            panel.chatKeyDown()
            panel.chatKeyUp()
            for _ in 0..<160 where panel.hasPendingChatPress { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertFalse(panel.hasPendingChatPress)
            print(
                "LAB", i + 1, target.windowID, model.context?.label ?? "-", model.context?.image?.dimensionText ?? "-",
                model.selectionHint ?? "-", Int(Date().timeIntervalSince(time) * 1000))
            XCTAssertEqual(model.context?.image != nil, i < 7, "Fixture \(i+1)")
            if i < 7 {
                if i < 5 { XCTAssertEqual(model.context?.screenRect?.size, CGSize(width: 270, height: 170)) }
                XCTAssertTrue(model.context?.needsImageReview == true)
                XCTAssertTrue(model.context?.screenRect?.contains(pointer) == true)
            }
            XCTAssertFalse(model.isListening)
            XCTAssertTrue(model.messages.isEmpty)
            panel.hideWindow()
        }
        guard fixtureWindow() != nil else {
            XCTFail("Browser changed")
            return
        }
        // Exercise KoK's own down/up handlers with the actual browser and floating panel.
        let liveMouse = NSEvent.mouseLocation
        let overImage = [36, 340, 644].contains { x in
            CGRect(x: origin.x + CGFloat(x), y: top - origin.y - 314, width: 270, height: 170)
                .insetBy(dx: 12, dy: 12).contains(liveMouse)
        }
        pointer = overImage ? liveMouse : CGPoint(x: origin.x + 171, y: top - origin.y - 229)
        model.input = "保留草稿"
        panel.chatKeyDown()
        panel.chatKeyUp()
        for _ in 0..<160 where panel.hasPendingChatPress { try await Task.sleep(for: .milliseconds(20)) }
        print(
            "LIVE TAP", pointer == liveMouse, model.context?.image?.dimensionText ?? "-",
            model.selectionHint ?? "-", "key", panel.panel?.isKeyWindow == true,
            "active", NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")
        XCTAssertTrue(model.context?.screenRect?.contains(pointer) == true)
        XCTAssertTrue(model.context?.needsImageReview == true)
        XCTAssertEqual(model.input, "保留草稿")
        XCTAssertTrue(model.messages.isEmpty)
        guard (attribute(window, kAXTitleAttribute) as? String)?.contains("KoK Hover Lab 6A71") == true else {
            XCTFail("Browser changed")
            return
        }
        let choices = [(171, 229), (475, 229), (779, 229), (54, 44)]
        let positions = choices.map { CGPoint(x: origin.x + CGFloat($0.0), y: top - origin.y - CGFloat($0.1)) }
        let second = try XCTUnwrap(
            positions.first {
                !(panel.panel?.frame.contains($0) ?? true) && !(model.context?.screenRect?.contains($0) ?? true)
            })
        let initialCopies = simulatedCopies
        pointer = second
        panel.chatKeyDown()
        panel.chatKeyUp()
        for _ in 0..<160 where panel.hasPendingChatPress { try await Task.sleep(for: .milliseconds(20)) }
        print("REPEAT TAP", model.context?.image?.dimensionText ?? "-", model.selectionHint ?? "-")
        XCTAssertTrue(model.context?.screenRect?.contains(second) == true)
        XCTAssertEqual(simulatedCopies, initialCopies)
        XCTAssertEqual(model.input, "保留草稿")
        XCTAssertFalse(model.isListening)
        XCTAssertTrue(model.messages.isEmpty)
    }
}
