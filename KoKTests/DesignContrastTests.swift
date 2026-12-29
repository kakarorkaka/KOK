//
//  DesignContrastTests.swift
//  KoKTests
//
//  Quiet Instrument 的两条硬约束：
//  1. chrome 上的固定浅色文字，在**最亮的桌面**下也必须达到 WCAG AA；
//  2. 任何靠玻璃的表面都必须自带不透明底，不能让壁纸决定正文对比度。
//
//  第一条用纯数值断言；第二条用离屏渲染后在纯白背景上取中心像素，
//  像素仍然够暗才算通过（这条正是之前「浅色桌面整块变中灰」的回归护栏）。
//

import XCTest
import SwiftUI
import AppKit

@MainActor
final class DesignContrastTests: XCTestCase {

    // MARK: - 数值对比度

    private func luminance(_ color: NSColor) -> CGFloat {
        let c = color.usingColorSpace(.sRGB) ?? color
        func linear(_ v: CGFloat) -> CGFloat {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(c.redComponent)
            + 0.7152 * linear(c.greenComponent)
            + 0.0722 * linear(c.blueComponent)
    }

    private func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: alpha
        )
    }

    /// 把半透明前景压在底色上。
    private func blend(_ foreground: NSColor, over background: NSColor) -> NSColor {
        let f = foreground.usingColorSpace(.sRGB) ?? foreground
        let b = background.usingColorSpace(.sRGB) ?? background
        let alpha = f.alphaComponent
        return NSColor(
            srgbRed: f.redComponent * alpha + b.redComponent * (1 - alpha),
            green: f.greenComponent * alpha + b.greenComponent * (1 - alpha),
            blue: f.blueComponent * alpha + b.blueComponent * (1 - alpha),
            alpha: 1
        )
    }

    /// chrome 玻璃现在的底：石墨渐变的两端。
    private let chromeBaseTop = NSColor(srgbRed: 0x25 / 255, green: 0x28 / 255, blue: 0x2E / 255, alpha: 1)
    private let chromeBaseBottom = NSColor(srgbRed: 0x11 / 255, green: 0x13 / 255, blue: 0x17 / 255, alpha: 1)

    func testChromeTextMeetsAAOnBothEndsOfTheGraphiteBase() {
        for base in [chromeBaseTop, chromeBaseBottom] {
            let text = blend(NSColor.white.withAlphaComponent(0.94), over: base)
            XCTAssertGreaterThanOrEqual(contrast(text, base), 4.5, "chrome 正文在石墨底上必须达到 AA")
        }
    }

    func testChromeSecondaryAndMutedTextMeetAA() {
        for base in [chromeBaseTop, chromeBaseBottom] {
            let secondary = blend(NSColor.white.withAlphaComponent(0.62), over: base)
            let muted = blend(NSColor.white.withAlphaComponent(0.50), over: base)
            XCTAssertGreaterThanOrEqual(contrast(secondary, base), 4.5)
            XCTAssertGreaterThanOrEqual(contrast(muted, base), 4.5)
        }
    }

    func testFocusRingIsVisibleAgainstFieldBackground() {
        // 设置输入框的焦点环：必须 ≥ 3:1，否则键盘用户看不到焦点在哪。
        let field = hex(0xF3F0EB) // surfaceSubtle（浅色外观）
        let ring = hex(0x1C1A18)  // 强调色 strong 的深色一端
        XCTAssertGreaterThanOrEqual(contrast(ring, field), 3.0)
    }

    func testPaperInkMeetsAAOnPaper() {
        let ink = hex(0x1C1A18)
        for paper in [hex(0xFBFAF8), hex(0xF4F1EC)] {
            XCTAssertGreaterThanOrEqual(contrast(ink, paper), 4.5)
        }
    }

    // MARK: - 离屏渲染：玻璃必须自带不透明底

    private func centerLuminance<V: View>(
        of view: V,
        size: CGSize = CGSize(width: 320, height: 200),
        backdrop: Color = .white
    ) throws -> CGFloat {
        let content = ZStack {
            backdrop
            view
        }
        .frame(width: size.width, height: size.height)

        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff)
        else {
            XCTFail("离屏渲染失败")
            return 1
        }
        let center = CGPoint(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)
        guard let color = rep.colorAt(x: Int(center.x), y: Int(center.y))?.usingColorSpace(.sRGB) else {
            XCTFail("取不到中心像素")
            return 1
        }
        return luminance(color)
    }

    func testChromeGlassStaysDarkOverAWhiteDesktop() throws {
        let value = try centerLuminance(of: KOKChromeGlassBackground())
        XCTAssertLessThan(value, 0.10, "chrome 玻璃在纯白桌面上也必须保持深色，否则白字会失去对比")
    }

    func testChatPanelStaysDarkOverAWhiteDesktop() throws {
        let value = try centerLuminance(of: KOKChatPanelBackground())
        XCTAssertLessThan(value, 0.10, "对话面板必须自带暖石墨底，不能让壁纸决定正文对比度")
    }

    func testWarmGlassHUDStaysDarkInDarkAppearance() throws {
        let value = try centerLuminance(
            of: KOKWarmGlassBackground().environment(\.colorScheme, .dark)
        )
        XCTAssertLessThan(value, 0.12, "HUD 在深色外观下必须自带深底，浅色桌面不能把文字洗掉")
    }

    func testWarmGlassHUDStaysLightInLightAppearance() throws {
        let value = try centerLuminance(
            of: KOKWarmGlassBackground().environment(\.colorScheme, .light),
            backdrop: .black
        )
        XCTAssertGreaterThan(value, 0.55, "HUD 在浅色外观下应该保持暖白纸面")
    }

    // MARK: - 渲染冒烟：关键界面不能崩

    /// Swift 6.3 的 isolated deinit 在 XCTest 下会释放崩溃，
    /// 所以承载视图的 NSHostingView 一律留着不释放，等进程退出时一起回收。
    private static var retainedHosts: [NSView] = []

    @discardableResult
    private func renderHosted<V: View>(_ view: V, size: CGSize) -> NSBitmapImageRep? {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        Self.retainedHosts.append(host)
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    func testTranslationActionsAtNarrowAndDefaultWidths() throws {
        func capture(_ model: ChatViewModel, name: String, width: Int, height: Int, scheme: ColorScheme) throws {
            let size = CGSize(width: width, height: height)
            let rep = try XCTUnwrap(renderHosted(ChatView(viewModel: model).environment(\.colorScheme, scheme), size: size))
            XCTAssertEqual(rep.size, size)
            if let folder = ProcessInfo.processInfo.environment["KOK_PREVIEW_DIR"] {
                let output = URL(fileURLWithPath: folder).appendingPathComponent("actions-\(name).png")
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: output)
            }
        }
        let source = "Could we move the meeting to Friday?"
        for editable in [false, true] {
            let model = ChatViewModel()
            model.activeAction = .translate
            var card = ChatMessage(role: .assistant, parts: [.text("我们能把会议改到周五吗？")],
                transformSource: source, transformActionId: ChatAction.translate.rawValue)
            #if DEBUG
            if editable { card.replacementTarget = .preview(source: source) }
            #endif
            model.messages = [card]
            model.adoptLatestTransformCardAsCurrent()
            for width in [360, 408, 480] {
                let name = (editable ? "editable-" : "") + String(width)
                try capture(model, name: name, width: width, height: 220, scheme: .dark)
                try capture(model, name: "light-" + name, width: width, height: 220, scheme: .light)
                // 窗口两侧各 12pt，卡片内边距各 16pt。比较复制前后真实按钮栏布局。
                let available = CGFloat(width - 56)
                var measurements: [CGSize] = []
                for copied in [false, true] {
                    let actions = TranslationActionBar(message: card, isCurrent: true, copied: copied,
                        isSpeaking: false, showRetry: true, onReplace: {}, onCopy: {},
                        onRetranslate: {}, onSpeak: {}, onAskFollowUp: {})
                    XCTAssertEqual(actions.offersReplacement, card.canReplaceSource)
                    let renderer = ImageRenderer(content: actions)
                    renderer.proposedSize = ProposedViewSize(width: available, height: nil)
                    let size = try XCTUnwrap(renderer.nsImage).size
                    XCTAssertLessThanOrEqual(size.width, available)
                    XCTAssertLessThanOrEqual(size.height, 30)
                    measurements.append(size)
                }
                XCTAssertEqual(measurements.first, measurements.last)
            }
            if !editable {
                model.beginTypedQuestion()
                model.input = "这里的 move 是什么意思？"
                try capture(model, name: "followup", width: 480, height: 420, scheme: .dark)
            }
        }
    }

    func testTranslationOverflowUsesRealLineHeightAndAvailableWidth() throws {
        func measured(_ value: String, width: CGFloat) throws -> Bool {
            let source = Text(verbatim: value).font(KOKType.body).lineSpacing(3)
            let layout = TranslationPreviewLayout {
                source.lineLimit(TranslationPreviewLayout.lines)
                source.lineLimit(TranslationPreviewLayout.lines + 1)
            }
            let host = NSHostingView(rootView: layout.frame(width: width))
            Self.retainedHosts.append(host)
            return host.fittingSize.height > 0.5
        }
        XCTAssertFalse(try measured("Could we move the meeting to Friday?", width: 320))
        XCTAssertFalse(try measured("一\n二\n三", width: 320))
        XCTAssertTrue(try measured("一\n二\n三\n四", width: 320))
        let sentence = String(repeating: "短句和英文 mixed ", count: 7)
        XCTAssertTrue(try measured(sentence, width: 155))
        XCTAssertFalse(try measured(sentence, width: 660))
    }

    func testFlowPreviewsWithSyntheticContent() throws {
        func snapshot<V: View>(_ view: V, _ name: String, _ width: Int, _ height: Int) throws {
            let rep = try XCTUnwrap(renderHosted(view, size: CGSize(width: width, height: height)))
            if let folder = ProcessInfo.processInfo.environment["KOK_PREVIEW_DIR"] {
                let url = URL(fileURLWithPath: folder).appendingPathComponent("flow-\(name).png")
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
            }
        }
        let model = ChatViewModel()
        model.activeAction = .translate
        model.messages = [ChatMessage(role: .assistant, parts: [.text("请求超时后，请用同一个幂等键重试。服务器会识别重复请求，不会重复执行已完成的操作。")],
            transformSource: "When a request times out, retry it with the same idempotency key. The server uses this key to detect duplicate requests. If the first request succeeded, the operation will not be processed again.", transformActionId: ChatAction.translate.rawValue)]
        model.adoptLatestTransformCardAsCurrent()
        try snapshot(ChatView(viewModel: model).environment(\.colorScheme, .light), "long", 408, 320)
        for phase in [VoiceTypingPhase.listening, .polishing, .failed, .done] {
            let hud = VoiceTypingHUDModel()
            hud.phase = phase
            hud.targetAppName = "备忘录"
            hud.finishHint = phase == .listening ? "再按 Fn 结束" : ""
            hud.message = "输入位置已变化，文字已保留在 KoK。"
            let service = VoiceInputService()
            service.debugConfigure(transcript: "周五之前先跑测试，不要发布。", level: 0.7)
            try snapshot(VoiceTypingHUDView(model: hud, voice: service).environment(\.colorScheme, .dark), "hud-\(phase)", 344, 96)
        }
        try snapshot(OnboardingView(onOpenSettings: { _ in }, onDismiss: {}), "welcome", 360, 370)
    }

    func testSettingsTabsRenderWithoutCrashing() throws {
        if let directory = ProcessInfo.processInfo.environment["KOK_PREVIEW_DIR"] {
            let router = SettingsRouter.shared
            let previous = router.tab
            defer { router.tab = previous }
            router.tab = .general
            let rep = try XCTUnwrap(renderHosted(SettingsView().environment(\.colorScheme, .light),
                                                 size: CGSize(width: 1080, height: 720)))
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("settings-general.png"))
            for task in SettingsTask.allCases {
                router.task = task
                let page = try XCTUnwrap(renderHosted(SettingsView().environment(\.colorScheme, .light),
                                                       size: CGSize(width: 940, height: 650)))
                try XCTUnwrap(page.representation(using: .png, properties: [:])).write(
                    to: URL(fileURLWithPath: directory).appendingPathComponent("settings-\(task.rawValue).png"))
            }
        }
        let tabs: [(String, AnyView)] = [
            (SettingsTab.general.title, AnyView(GeneralSettingsPage())),
            (SettingsTab.permissions.title, AnyView(PermissionsPage())),
            (SettingsTab.models.title, AnyView(ModelConfigPage())),
            (SettingsTab.personal.title, AnyView(PersonalDataPage())),
            (SettingsTab.advanced.title, AnyView(AdvancedSettingsTab())),
            (SettingsTask.translation.title, AnyView(TranslationSettingsPage())),
            (SettingsTask.voiceInput.title, AnyView(VoiceInputSettingsPage())),
        ]
        for (name, view) in tabs {
            let rep = renderHosted(view, size: CGSize(width: 900, height: 700))
            XCTAssertNotNil(rep, "\(name) 页渲染失败")
            XCTAssertGreaterThan(rep?.pixelsWide ?? 0, 0, "\(name) 页没有像素")
        }
    }

    func testOnboardingRendersWithoutCrashing() throws {
        let view = OnboardingView(
            onOpenSettings: { _ in },
            onDismiss: {},
            onTrySample: {}
        )
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        XCTAssertNotNil(renderer.nsImage)
    }

    // MARK: - 性能基线（宽松护栏：只拦病态退化）

    func testSettingsHomeRenderStaysWithinBaseline() throws {
        let view = GeneralSettingsPage()

        let start = Date()
        _ = renderHosted(view, size: CGSize(width: 900, height: 700))
        let elapsed = Date().timeIntervalSince(start)

        // 实测在 0.1–0.4s；留足余量，只为拦住「渲染路径里做了同步网络 / 大文件读写」这类退化。
        XCTAssertLessThan(elapsed, 3.0, "通用设置页离屏渲染耗时 \(elapsed)s，超出基线")
    }
}
