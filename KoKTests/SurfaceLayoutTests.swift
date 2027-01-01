import AppKit
import SwiftUI
import XCTest

@MainActor
final class SurfaceLayoutTests: XCTestCase {
    // 与 DesignContrastTests 一致。规避 Swift 6.3 XCTest 在主队列释放嵌套
    // isolated deinit 时的崩溃。只保留测试专用的视图与模拟录音对象。
    private static var retainedHosts: [NSView] = []
    private static var retainedModels: [ChatViewModel] = []
    private static var retainedSelectionSpies: [SelectionSpy] = []

    private final class SelectionSpy: ScreenshotOverlayViewDelegate {
        var finished = 0
        var cancelled = 0
        var capture: SelectionProvider.Capture?
        func overlayViewDidBeginSelection(_ view: ScreenshotOverlayView) { }
        func overlayViewDidFinishSelection(_ view: ScreenshotOverlayView) {
            finished += 1
            capture = view.makeQuestionCapture()
        }
        func overlayViewDidRequestCancel(_ view: ScreenshotOverlayView) { cancelled += 1 }
        func overlayViewDidRequestCopy(_ view: ScreenshotOverlayView) { XCTFail("不应复制") }
        func overlayViewDidRequestSave(_ view: ScreenshotOverlayView) { XCTFail("不应保存") }
        func overlayViewDidRequestContext(_ view: ScreenshotOverlayView, reference: Bool) { XCTFail("不应打开动作面板") }
        func overlayViewDidRequestTranslate(_ view: ScreenshotOverlayView) { XCTFail("不应翻译") }
        func overlayViewDidRequestLongScreenshot(_ view: ScreenshotOverlayView) { XCTFail("不应长截图") }
    }

    func testQuestionAreaFinishesOnMouseUpWithoutEditorOrCopyCommands() throws {
        let bitmap = try ActionImage.sample(.readText)
        let size = CGSize(width: 600, height: 300)
        let screen = ScreenshotScreen(screen: try XCTUnwrap(NSScreen.main), cgImage: bitmap,
            image: NSImage(cgImage: bitmap, size: size), pixelatedImage: nil, pointSize: size, scale: 2)
        let view = ScreenshotOverlayView(screen: screen, screenIndex: 0)
        Self.retainedHosts.append(view)
        view.mode = .questionArea
        let spy = SelectionSpy()
        Self.retainedSelectionSpies.append(spy)
        view.delegate = spy
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        func key(_ value: String, code: UInt16) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: 0, context: nil, characters: value, charactersIgnoringModifiers: value, isARepeat: false,
                keyCode: code))
        }
        view.mouseDown(with: try mouse(.leftMouseDown, 20, 20))
        view.mouseUp(with: try mouse(.leftMouseUp, 21, 21))
        XCTAssertEqual(spy.finished, 0, "单击或极小选区应允许重新框选")
        view.mouseDown(with: try mouse(.leftMouseDown, 232, 142))
        view.mouseDragged(with: try mouse(.leftMouseDragged, 110, 90))
        XCTAssertTrue(view.handleKeyDown(try key("c", code: 8)))
        XCTAssertTrue(view.handleKeyDown(try key("s", code: 1)))
        XCTAssertTrue(view.handleKeyDown(try key("\r", code: 36)))
        XCTAssertEqual(spy.finished, 0)
        view.mouseUp(with: try mouse(.leftMouseUp, 32, 42))
        XCTAssertEqual(spy.finished, 1)
        XCTAssertEqual(spy.capture?.image?.width, 400)
        XCTAssertEqual(spy.capture?.image?.height, 200)
        XCTAssertTrue(view.subviews.isEmpty, "补图不应显示标注工具条")
        XCTAssertTrue(view.handleKeyDown(try key("", code: 53)))
        XCTAssertEqual(spy.cancelled, 1)
    }

    func testScreenshotToolbarFitsVerticalScreens() {
        for reference in [false, true] {
            let model = ScreenshotToolbarModel()
            model.forReference = reference
            for width in [500, 740, 1260] as [CGFloat] {
                let host = ScreenshotToolbarHostView(model: model, maxWidth: width)
                Self.retainedHosts.append(host)
                let size = host.sizeToFitContent()
                XCTAssertLessThanOrEqual(size.width, width + 1)
                XCTAssertGreaterThan(size.width, 250)
                XCTAssertGreaterThan(size.height, 40)
                if width == 500 { XCTAssertGreaterThan(size.height, 70) }
                if width == 1260 { XCTAssertLessThan(size.height, 50) }
            }
        }
    }

    func testScreenshotLabelAvoidsToolbarAndScreenEdges() throws {
        let screen = CGRect(x: 0, y: 0, width: 740, height: 800)
        for selection in [screen, CGRect(x: 715, y: 2, width: 24, height: 24),
                          CGRect(x: 694, y: 742, width: 32, height: 32)] {
            for toolbarY in [10, 40, 692] as [CGFloat] {
                let toolbar = CGRect(x: 40, y: toolbarY, width: 680, height: 80)
                let frame = try XCTUnwrap(ScreenshotOverlayView.sizeLabelFrame(
                    selection: selection, size: CGSize(width: 254, height: 24), bounds: screen, toolbar: toolbar))
                XCTAssertTrue(screen.contains(frame))
                XCTAssertFalse(frame.intersects(toolbar))
            }
        }
    }

    func testNoUnassignedShortcutsInVoiceInstructions() {
        let disabled = PanelStartCopy.make(needsService: false, asking: true, shortcutEnabled: false)
        XCTAssertFalse(disabled.title.contains("按住"))
        XCTAssertFalse(disabled.instruction?.contains("快捷键") ?? true)
        let smart = PanelStartCopy.make(needsService: false, asking: true, smartFn: true, shortcutEnabled: false)
        XCTAssertTrue(smart.title.contains("按住 Fn"))
    }

    func testMixedAndLongContextsAtMinimumPanelSize() throws {
        let sample = try ActionImage.sample(.readText)
        let image = try XCTUnwrap(ImageEncoder.encode(NSImage(cgImage: sample, size: .zero)))
        let text = String(repeating: "下一次设计评审，周五上午。\n", count: 1400)
        let selections: [SelectionProvider.Capture] = [
            .init(text: text, truncated: true),
            .init(text: "旧会议定在周四，参会人不变。", image: image),
            .init(text: "希望明天能给答复。")
        ]
        for (index, capture) in selections.enumerated() {
            let model = ChatViewModel(voice: VoiceFlowTests.FakeVoice())
            Self.retainedModels.append(model)
            model.activeAction = .chat
            model.messages = []
            model.context = capture
            model.input = "帮我总结"
            let view = ChatView(viewModel: model)
                .environment(\.colorScheme, index % 2 == 0 ? .light : .dark)
                .frame(width: 360, height: 320)
            try snapshot(view, named: "materials-\(index)", size: CGSize(width: 360, height: 320))
            XCTAssertEqual(model.context, capture)
        }
    }

    func testMicrophoneButtonAtMinimumVoicePanelSize() async throws {
        let voice = VoiceFlowTests.FakeVoice()
        let model = ChatViewModel(voice: voice)
        Self.retainedModels.append(model)
        model.voicePermissionCheck = { false }
        model.accessibilityTrustCheck = { false }
        model.voiceAutoSendCheck = { false }
        model.context = .init(text: "整理这段话。")
        model.beginVoice(captureSelection: false, trigger: .microphoneButton)
        defer { model.cancelVoice() }
        for _ in 0..<100 where !voice.isRecording { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.canFinishButtonRecording)
        let view = ChatView(viewModel: model)
            .environment(\.colorScheme, .light)
            .frame(width: 360, height: 320)
        try snapshot(view, named: "mic-button", size: CGSize(width: 360, height: 320))
        XCTAssertEqual(voice.finishCount, 0)
    }

    func testFormattedAnswerKeepsSourceCodeAndStreamingTail() {
        let raw = "## 结论\n- 正文\n```sh\n# 注释\n- 参数"
        XCTAssertEqual(MarkdownText(raw: raw).blocks, [
            .heading("结论"), .text("• 正文"), .code(language: "sh", content: "# 注释\n- 参数\n")
        ])
        XCTAssertEqual(MarkdownText(raw: "#123\n```\n*\n```\n完成").blocks, [
            .text("#123"), .code(language: nil, content: "*\n"), .text("完成")
        ])
    }

    func testLongUnicodeSelectionKeepsGraphemes() {
        let text = String(repeating: "联合开发 👩🏽‍💻", count: 1300)
        let parts = QuestionTextChunks.split(text)
        XCTAssertEqual(parts.joined(), text)
        XCTAssertTrue(parts.allSatisfy { $0.count <= 480 })
    }

    private func snapshot<V: View>(_ view: V, named name: String, size: CGSize) throws {
        let host = NSHostingView(rootView: view)
        Self.retainedHosts.append(host)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        XCTAssertEqual(host.frame.size, size)
        if let folder = ProcessInfo.processInfo.environment["KOK_PREVIEW_DIR"] {
            let url = URL(fileURLWithPath: folder).appendingPathComponent("flow-\(name).png")
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        }
    }
}
