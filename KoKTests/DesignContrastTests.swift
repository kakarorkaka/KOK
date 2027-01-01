//
//  DesignContrastTests.swift
//  KoKTests
//
//  Quiet Instrument 的硬约束：
//  1. chrome / 纸面 / 气泡上的文字，在浅色与深色外观下都必须达到 WCAG AA；
//  2. 任何靠玻璃的表面都必须自带不透明底，不能让壁纸决定正文对比度；
//  3. 主面板跟随系统外观，对话、翻译与无结果空态共用同一张动态纸面，切换不跳色。
//
//  数值对比度按外观解析动态语义色后计算（不走位图渲染的色彩空间）；
//  第二条用离屏渲染后取中心像素，在相反颜色的桌面上仍然保持应有明暗才算通过。
//

import XCTest
import HotKey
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

    /// chrome 玻璃的底：浅色是暖白纸面，深色是石墨渐变的两端。
    private let chromeLightTop = NSColor(srgbRed: 0xFB / 255, green: 0xFA / 255, blue: 0xF8 / 255, alpha: 1)
    private let chromeLightBottom = NSColor(srgbRed: 0xF4 / 255, green: 0xF1 / 255, blue: 0xEC / 255, alpha: 1)
    private let chromeDarkTop = NSColor(srgbRed: 0x25 / 255, green: 0x28 / 255, blue: 0x2E / 255, alpha: 1)
    private let chromeDarkBottom = NSColor(srgbRed: 0x11 / 255, green: 0x13 / 255, blue: 0x17 / 255, alpha: 1)

    func testChromeSemanticTextMeetsAAInBothAppearances() {
        let cases: [(NSAppearance.Name, [NSColor])] = [
            (.aqua, [chromeLightTop, chromeLightBottom]),
            (.darkAqua, [chromeDarkTop, chromeDarkBottom]),
        ]
        for (appearance, bases) in cases {
            for base in bases {
                for (name, token) in [
                    ("正文", KOKColorToken.chromeText),
                    ("次级", KOKColorToken.chromeTextSecondary),
                    ("弱化", KOKColorToken.chromeTextMuted),
                ] {
                    let text = KOKColorToken.resolved(token, appearance: appearance)
                    XCTAssertGreaterThanOrEqual(
                        contrast(blend(text, over: base), base), 4.5,
                        "chrome \(name)文字在\(appearance == .darkAqua ? "深色" : "浅色") chrome 底上必须达到 AA"
                    )
                }
            }
        }
    }

    func testPanelSemanticTextMeetsAAInBothAppearances() {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for baseToken in [KOKColorToken.panelTop, KOKColorToken.panelBottom] {
                let base = KOKColorToken.resolved(baseToken, appearance: appearance)
                for (name, token) in [
                    ("正文", KOKColorToken.ink),
                    ("次级", KOKColorToken.inkSecondary),
                    ("弱化", KOKColorToken.inkMuted),
                ] {
                    let text = KOKColorToken.resolved(token, appearance: appearance)
                    XCTAssertGreaterThanOrEqual(
                        contrast(blend(text, over: base), base), 4.5,
                        "\(appearance == .darkAqua ? "深色" : "浅色")纸面上的\(name)文字必须达到 AA"
                    )
                }
            }
        }
    }

    func testUserBubbleTextMeetsAAInBothAppearances() {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            // 气泡盖在面板顶部纸面上；先算出实际混色结果，再与墨色比较。
            let paper = KOKColorToken.resolved(KOKColorToken.panelTop, appearance: appearance)
            let fill = KOKColorToken.resolved(KOKColorToken.bubbleFill, appearance: appearance)
            let bubble = blend(fill, over: paper)
            let ink = KOKColorToken.resolved(KOKColorToken.ink, appearance: appearance)
            XCTAssertGreaterThanOrEqual(
                contrast(ink, bubble), 4.5,
                "\(appearance == .darkAqua ? "深色" : "浅色")气泡里的正文必须达到 AA"
            )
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

    func testChromeGlassFollowsSystemAppearanceOverOppositeDesktops() throws {
        let light = try centerLuminance(
            of: KOKChromeGlassBackground().environment(\.colorScheme, .light),
            backdrop: .black
        )
        XCTAssertGreaterThan(light, 0.55, "浅色 chrome 即使放在纯黑桌面上也必须保持暖白纸面")

        let dark = try centerLuminance(
            of: KOKChromeGlassBackground().environment(\.colorScheme, .dark)
        )
        XCTAssertLessThan(dark, 0.10, "深色 chrome 玻璃在纯白桌面上也必须保持深色")
    }

    func testChatPanelFollowsSystemAppearanceOverOppositeDesktops() throws {
        let light = try centerLuminance(
            of: KOKChatPanelBackground().environment(\.colorScheme, .light),
            backdrop: .black
        )
        XCTAssertGreaterThan(light, 0.60, "浅色主面板不能依赖桌面，必须自带暖白纸面")

        let dark = try centerLuminance(
            of: KOKChatPanelBackground().environment(\.colorScheme, .dark)
        )
        XCTAssertLessThan(dark, 0.10, "深色主面板必须自带暖石墨底，不能让壁纸决定正文对比度")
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

    // MARK: - 无选区中性提示 / 对话与翻译同底

    func testCaptureHintReplacesEmptyStateCopyWithoutPermissionGuidance() {
        let hint = "没有读到选中的文字。可能是没有选中，或这个 App 不支持用 ⌘C 读取。请手动复制纯文字，再点「粘贴并翻译」。"
        let copy = PanelStartCopy.displayed(needsService: false, asking: false, hint: hint)
        XCTAssertEqual(copy.title, "翻译选中文字")
        XCTAssertEqual(copy.instruction, hint, "中性提示必须替换通用操作说明，避免重复")
        XCTAssertNil(copy.privacyNote, "捕获失败提示不附带权限引导")
        XCTAssertNil(copy.actionTitle)
        XCTAssertFalse(copy.instruction?.contains("辅助功能") ?? true)
        XCTAssertFalse(copy.instruction?.contains("选中后按快捷键") ?? true)

        // 基础翻译空态不再宣称「首次用到时才请求权限」：引导里可以提前授权。
        let base = PanelStartCopy.make(needsService: false, asking: false)
        XCTAssertFalse((base.privacyNote ?? "").contains("首次用到"))
        XCTAssertFalse((base.privacyNote ?? "").contains("辅助功能"))
        XCTAssertTrue((base.privacyNote ?? "").contains("翻译服务"))

        // 没有可用服务时仍以服务恢复为先，不被捕获提示覆盖。
        XCTAssertEqual(
            PanelStartCopy.displayed(needsService: true, asking: false, hint: hint),
            PanelStartCopy.make(needsService: true, asking: false)
        )
        // 没有捕获提示时保持原空态说明。
        XCTAssertEqual(
            PanelStartCopy.displayed(needsService: false, asking: false, hint: nil),
            PanelStartCopy.make(needsService: false, asking: false)
        )
    }

    func testCaptureHintViewRendersInBothAppearances() throws {
        for scheme in [ColorScheme.light, .dark] {
            let view = PanelStartView(
                needsService: false,
                asking: false,
                shortcut: "⌘2",
                openSettings: {},
                hint: "没有读到选中的文字。可能是没有选中，或这个 App 不支持用 ⌘C 读取。请手动复制纯文字，再点「粘贴并翻译」。",
                onPaste: {}, onTranslate: { _ in }
            )
            .environment(\.colorScheme, scheme)
            let rep = try XCTUnwrap(renderHosted(view, size: CGSize(width: 360, height: 166)))
            XCTAssertGreaterThan(rep.pixelsWide, 0)
        }
    }

    /// 对话、翻译结果、无选区空态必须共用同一张动态纸面：
    /// 取面板左侧只露出背景的位置，比对浅 / 深两种外观下的实际像素亮度。
    func testChatAndTranslationShareTheSameDynamicPanelInBothAppearances() throws {
        let manager = EngineManager.shared
        let previous = (manager.providers, manager.selectedEngineId, manager.chatEngineId)
        defer { (manager.providers, manager.selectedEngineId, manager.chatEngineId) = previous }
        let model = ProviderModel(id: UUID(), name: "离线示例", modelName: "test", isEnabled: true)
        manager.providers = [Provider(id: UUID(), name: "测试", type: .openAICompatible,
                                      apiURL: "https://example.invalid", apiKey: "test", isEnabled: true, models: [model])]
        manager.selectedEngineId = model.id
        manager.chatEngineId = model.id
        func backgroundLuminance(_ model: ChatViewModel, scheme: ColorScheme) throws -> CGFloat {
            let size = CGSize(width: 420, height: 320)
            let rep = try XCTUnwrap(
                renderHosted(ChatView(viewModel: model).environment(\.colorScheme, scheme), size: size)
            )
            // 左侧 6pt 是面板背景留白；高度中点避开顶部工具栏与底部渐隐。
            let x = Int((CGFloat(rep.pixelsWide) * 6 / size.width).rounded())
            let y = rep.pixelsHigh / 2
            let color = try XCTUnwrap(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            return luminance(color)
        }

        let translate = ChatViewModel()
        translate.activeAction = .translate
        translate.messages = [ChatMessage(
            role: .assistant,
            parts: [.text("我们能把会议改到周五吗？")],
            transformSource: "Could we move the meeting to Friday?",
            transformActionId: ChatAction.translate.rawValue
        )]
        translate.adoptLatestTransformCardAsCurrent()

        let noSelection = ChatViewModel()
        XCTAssertFalse(noSelection.needsEngineSetup)
        noSelection.usageRecorder = { _, _, _ in }
        noSelection.activeAction = .translate
        noSelection.handleCaptureFailure(accessibilityTrusted: true)

        for scheme in [ColorScheme.light, .dark] {
            let chat = ChatViewModel()
            chat.activeAction = .chat
            if let folder = ProcessInfo.processInfo.environment["KOK_PREVIEW_DIR"] {
                for (name, model) in [("empty", noSelection), ("chat", chat), ("translation", translate)] {
                    let image = try XCTUnwrap(renderHosted(ChatView(viewModel: model).environment(\.colorScheme, scheme),
                                                           size: CGSize(width: 480, height: name == "chat" ? 420 : 220)))
                    let path = URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(scheme).png")
                    try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: path)
                }
            }
            let chatLuminance = try backgroundLuminance(chat, scheme: scheme)
            let resultLuminance = try backgroundLuminance(translate, scheme: scheme)
            let emptyLuminance = try backgroundLuminance(noSelection, scheme: scheme)
            XCTAssertEqual(
                chatLuminance, resultLuminance, accuracy: 0.02,
                "对话切到翻译结果时面板背景不能跳色（\(scheme == .dark ? "深色" : "浅色")）"
            )
            XCTAssertEqual(
                chatLuminance, emptyLuminance, accuracy: 0.02,
                "无选区空态与对话必须共用同一张纸面（\(scheme == .dark ? "深色" : "浅色")）"
            )
        }
    }

    func testHistoricalTranslationCardUsesTighterPaddingThanCurrent() throws {
        let message = ChatMessage(
            role: .assistant,
            parts: [.text("我们能把会议改到周五吗？")],
            transformSource: "Could we move the meeting to Friday?",
            transformActionId: ChatAction.translate.rawValue
        )
        func height(isCurrent: Bool) throws -> CGFloat {
            let card = TranslationCard(
                message: message,
                isStreaming: false,
                isCurrent: isCurrent,
                isSpeakingSource: false,
                isSpeakingResult: false,
                failure: nil,
                onCopy: {},
                copied: false,
                onReplace: {},
                onAskFollowUp: {},
                onRetranslate: {},
                onSpeakSource: {},
                onSpeakResult: {}
            )
            let renderer = ImageRenderer(content: card)
            renderer.proposedSize = ProposedViewSize(width: 460, height: nil)
            return try XCTUnwrap(renderer.nsImage).size.height
        }
        let current = try height(isCurrent: true)
        let history = try height(isCurrent: false)
        XCTAssertGreaterThan(history, 0)
        XCTAssertLessThan(history, current, "历史翻译卡片应比当前卡片收紧边距")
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
                try capture(model, name: name, width: width, height: 168, scheme: .dark)
                try capture(model, name: "light-" + name, width: width, height: 168, scheme: .light)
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
                try capture(model, name: "followup-light", width: 480, height: 420, scheme: .light)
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

    func testFlowPreviewsWithSyntheticContent() async throws {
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
        let suite = "KoK-Flow-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = EngineManager(credentials: SecureCredentials(store: InMemoryCredentialStore(), defaults: defaults),
                                    defaults: defaults)
        let demo = ProviderModel(id: UUID(), name: "示例服务", modelName: "fixture", isEnabled: true)
        manager.providers = [.init(id: UUID(), name: "示例服务", type: .openAICompatible,
            apiURL: "https://example.invalid", apiKey: "", isEnabled: true, models: [demo])]
        manager.chatEngineId = demo.id
        let prompt = ChatViewModel(services: manager)
        XCTAssertFalse(prompt.needsEngineSetup)
        let sample = try ActionImage.sample(.readText)
        let image = try XCTUnwrap(ImageEncoder.encode(NSImage(cgImage: sample, size: .zero)))
        prompt.messages = []
        prompt.startShortcutSelection { .init(image: image, label: "复制的图片") }
        await prompt.finishShortcutTap()
        try snapshot(SelectionBorder(compact: false).background(Color.gray.opacity(0.2)), "selection-border", 340, 180)
        prompt.input = "这次设计评审是几点？"
        try snapshot(ChatView(viewModel: prompt).environment(\.colorScheme, .light), "pointed", 460, 420)
        prompt.isListening = true
        prompt.accessibilityTrustCheck = { true }
        try snapshot(ChatView(viewModel: prompt).environment(\.colorScheme, .dark), "pointed-hold", 420, 320)
        prompt.isListening = false
        prompt.startShortcutSelection { .init(image: image, label: "悬停图片", needsImageReview: true) }
        await prompt.finishShortcutTap()
        prompt.input = "帮我回复客户，周五可以交测试版，不要承诺上线日期。"
        try snapshot(ChatView(viewModel: prompt).environment(\.colorScheme, .light), "hover-preview", 412, 484)
        let fake = VoiceFlowTests.FakeVoice()
        fake.audioLevel = 0.56
        fake.transcript = "帮我回复客户，周五可以交测试版，不要承诺上线日期。"
        let fn = ChatViewModel(voice: fake)
        fn.voicePermissionCheck = { false }
        fn.accessibilityTrustCheck = { true }
        fn.startShortcutSelection { .init(image: image, label: "悬停图片", needsImageReview: true) }
        await fn.finishShortcutTap()
        fn.beginVoice(captureSelection: false, command: .newTask)
        await Task.yield()
        try snapshot(ChatView(viewModel: fn).environment(\.colorScheme, .light), "fn-command", 460, 320)
        try snapshot(ChatView(viewModel: fn).environment(\.colorScheme, .dark), "fn-small", 360, 320)
        fn.cancelVoice()
        prompt.startShortcutSelection { .init(failure: .unreadableImage) }
        await prompt.finishShortcutTap()
        try snapshot(ChatView(viewModel: prompt).environment(\.colorScheme, .light), "pointed-missed", 360, 380)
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
        let welcome = OnboardingView(onOpenSettings: { _ in }, onDismiss: {}, onTrySample: {},
                                     accessibilityGranted: false, serviceAvailable: true, onActions: {})
        for scheme in [ColorScheme.light, .dark] {
            try snapshot(welcome.environment(\.colorScheme, scheme), "welcome-\(scheme)", 520, 460)
        }
    }

    func testVoiceCreatorWithSyntheticPlan() async throws {
        let item = VoiceActionBinding(id: UUID(), name: "语音转商务英文",
            plan: VoiceActionPlan(tone: .business, delivery: .insert),
            shortcut: .init(key: .j, modifiers: [.command, .option]), enabled: true, backend: "system", service: "example")
        for scheme in [ColorScheme.light, .dark] {
            let view = VoiceActionCreator(editing: item, exampleService: "示例服务")
                .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme)
            let rep = try XCTUnwrap(renderHosted(view, size: .init(width: 570, height: 610)))
            if let directory = ProcessInfo.processInfo.environment["KOK_PREVIEW_DIR"] {
                try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent("creator-\(scheme).png"))
            }
        }
    }

    func testLocalToolTrialsRenderWithSyntheticSamples() async throws {
        for tool in ActionTool.allCases {
            let size = CGSize(width: 530, height: 515)
            let view = ActionToolTrial(action: .local(tool), tool: tool, saved: {})
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, .light)
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            Self.retainedHosts.append(host)
            XCTAssertLessThanOrEqual(host.fittingSize.height, size.height)
            guard let dir = ProcessInfo.processInfo.environment["KOK_PREVIEW_DIR"] else { continue }
            try await Task.sleep(for: .milliseconds(tool.needsImage ? 850 : 100))
            host.layoutSubtreeIfNeeded()
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("trial-\(tool.rawValue).png"))
        }
    }

    func testActionSurfacesWithSyntheticText() async throws {
        let suite = "KoKActions.Layout.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ActionStore(defaults: defaults)
        let input = "你们这个价格还是有点贵，我们再考虑一下。"
        let action = try XCTUnwrap(ActionStore.templates.first { $0.name == "帮我回复" })
        try store.save(action)
        let config = EngineConfig(id: UUID(), name: "示例服务", type: .openAICompatible, apiURL: "", apiKey: "", modelName: "demo", isEnabled: true)
        let run = ActionRun { messages, _ in
            let hasImage = messages.contains(where: \.hasImage)
            return AsyncThrowingStream { continuation in
                continuation.yield(hasImage
                    ? "设计评审从周四下午 3 点改到了周五上午 10:30。新邀请没有列出参会人，无法确认名单是否有变化。"
                    : "理解，预算确实需要仔细考虑。方便说说您最在意的功能吗？我可以帮您看看有没有更合适的方案。")
                continuation.finish()
            }
        }
        let model = ActionWorkspace(store: store, run: run, suggestions: GuidedAction.featured.map(\.template), engine: { config })
        func snapshot<V: View>(_ view: V, _ name: String, _ width: Int, _ height: Int) throws {
            for appearance in [ColorScheme.light, .dark] {
                let rep = try XCTUnwrap(renderHosted(view.environment(\.colorScheme, appearance), size: .init(width: width, height: height)))
                if let dir = ProcessInfo.processInfo.environment["KOK_PREVIEW_DIR"] {
                    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: dir).appendingPathComponent("action-\(name)-\(appearance).png"))
                }
            }
        }
        let workspace = ActionWorkspaceView(model: model, close: {}, settings: { _ in }, replace: {})
        model.prepare(input: ActionInput(text: input), action: nil, hint: nil)
        try snapshot(workspace, "menu", 480, 456)
        try snapshot(workspace, "narrow", 390, 370)
        let editor = ActionEditorSheet(context: .init(action: action, isNew: false, title: "编辑动作", subtitle: nil), onSaved: { _ in })
        try snapshot(editor, "editor", 580, 552)
        try snapshot(ActionTrialView(action: action), "trial", 520, 458)
        model.execute(action)
        for _ in 0..<50 where run.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(run.complete)
        try snapshot(workspace, "result", 480, 456)
        let sample = NSBitmapImageRep(cgImage: try ActionImage.sample(.readText))
        let reference = try ActionReference(data: XCTUnwrap(sample.representation(using: .png, properties: [:])))
        model.prepare(input: .init(reference: reference), action: nil, hint: nil)
        try snapshot(workspace, "reference", 480, 456)
        model.setText("会议原定周四下午三点，参会人不变。")
        model.question = "对照新的邀请，哪些信息有变化？"
        try snapshot(workspace, "combined", 480, 500)
        model.ask()
        for _ in 0..<50 where run.busy { try await Task.sleep(for: .milliseconds(10)) }
        try snapshot(workspace, "answer", 480, 500)
        model.prepare(input: .init(reference: reference), action: nil, hint: nil)
        model.select(GuidedAction.reply.template, adHoc: true)
        model.intent = "告诉对方周五上午可以，问一下会议室。"
        try snapshot(workspace, "reference-reply", 480, 456)
        try snapshot(DiscoverTextPreview(action: GuidedAction.screenshot.template, shared: false, saved: {}), "ask", 560, 565)
        try snapshot(DiscoverTextPreview(action: GuidedAction.reply.template, shared: false, saved: {}), "reply", 560, 565)
    }

    func testSettingsTabsRenderWithoutCrashing() throws {
        if let directory = ProcessInfo.processInfo.environment["KOK_PREVIEW_DIR"] {
            let router = SettingsRouter.shared
            let previous = (router.tab, router.task)
            defer { router.tab = previous.0; router.task = previous.1 }
            router.tab = .general
            let rep = try XCTUnwrap(renderHosted(SettingsView().environment(\.colorScheme, .light),
                                                 size: CGSize(width: 1080, height: 720)))
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("settings-general.png"))
            for task in SettingsTask.allCases {
                router.task = task
                let page = try XCTUnwrap(renderHosted(SettingsView().environment(\.colorScheme, .light),
                                                       size: CGSize(width: 1080, height: 720)))
                try XCTUnwrap(page.representation(using: .png, properties: [:])).write(
                    to: URL(fileURLWithPath: directory).appendingPathComponent("settings-\(task.rawValue).png"))
            }
        }
        let daily = BuiltinServiceUsage.Amount(limit: 50, used: 3, remaining: 47)
        let usage = BuiltinServiceUsage(
            day: "2027-01-01", model: "kok-flash", install: daily, ip: daily, global: daily,
            month: "2027-01", plan: "pro", proUntil: "2027-01-31",
            credits: .init(chat: .init(limit: 3000, remaining: 2701), asr: .init(limit: 600, remaining: 470))
        )
        let tabs: [(String, AnyView)] = [
            (SettingsTab.general.title, AnyView(GeneralSettingsPage())),
            (SettingsTab.permissions.title, AnyView(PermissionsPage())),
            (SettingsTab.models.title, AnyView(ModelConfigPage(usagePreview: usage))),
            (SettingsTab.personal.title, AnyView(PersonalDataPage())),
            (SettingsTab.advanced.title, AnyView(AdvancedSettingsTab())),
            (SettingsTask.translation.title, AnyView(TranslationSettingsPage())),
            (SettingsTask.actions.title, AnyView(ActionSettingsPage())),
            (SettingsTask.discover.title, AnyView(ActionDiscoveryPage())),
            (SettingsTask.voiceInput.title, AnyView(VoiceInputSettingsPage())),
        ]
        for (name, view) in tabs {
            for scheme in [ColorScheme.light, .dark] {
                let size = scheme == .light ? CGSize(width: 896, height: 720) : CGSize(width: 776, height: 590)
                let rep = try XCTUnwrap(renderHosted(view.environment(\.colorScheme, scheme), size: size), "\(name) 页渲染失败")
                XCTAssertEqual(rep.size, size)
                if name != SettingsTab.personal.title, name != SettingsTab.advanced.title,
                   let directory = ProcessInfo.processInfo.environment["KOK_PREVIEW_DIR"] {
                    let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("settings-\(name)-\(scheme).png"))
                }
            }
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
