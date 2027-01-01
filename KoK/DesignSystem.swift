//
//  DesignSystem.swift
//  KoK
//
//  「静电流 Quiet Current」视觉系统：颜色、字号、圆角、间距与可复用零部件。
//
//  强调色策略（2026-12-24，方案 A）：
//  - 交互强调色是固定的原生石墨（#1F1F21 / #E6E6EA）：主按钮、开关、选中态、链接与焦点环；
//  - 录音红（#FF3B30 / #FF453A）只用于语音、录音和音频信号；
//  - 品牌 K 与 App 图标改为原生石墨 + 白色 K；错误 / 危险仍用独立红色语义色；成功 / 警告也各有独立语义色。
//

import AppKit
import QuartzCore
import SwiftUI

// MARK: - 间距、圆角、动效

enum KOKSpace {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let sm: CGFloat = 12
    static let md: CGFloat = 16
    static let lg: CGFloat = 20
    static let xl: CGFloat = 24
}

enum KOKRadius {
    static let window: CGFloat = 18
    static let card: CGFloat = 14
    static let control: CGFloat = 12
    static let chip: CGFloat = 8
    static let keycap: CGFloat = 6
}

enum KOKMotion {
    // 四种语义节奏，SwiftUI 与 AppKit 共用同源数值。
    // - feedback：悬停、按下等只改颜色的即时回应。
    // - state：内容、图标、提示条的出现 / 消失 / 替换。
    // - layout：展开、折叠、面板尺寸变化。
    // - surface：整页 / 主状态切换，始终只用 opacity，不做横向滑动。
    static let feedbackDuration: TimeInterval = 0.10
    static let stateDuration: TimeInterval = 0.16
    static let layoutDuration: TimeInterval = 0.22
    static let surfaceDuration: TimeInterval = 0.26

    static let feedback = Animation.easeOut(duration: feedbackDuration)
    static let state = Animation.timingCurve(0.2, 0.75, 0.2, 1, duration: stateDuration)
    static let layout = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: layoutDuration)
    static let surface = Animation.timingCurve(0.22, 0.7, 0.25, 1, duration: surfaceDuration)
    /// 「减少动态效果」下仍允许的短淡入；不提供位移、缩放或尺寸插值。
    static let reducedFade = Animation.easeOut(duration: 0.08)

    // 旧代码沿用的名字，保留为别名，避免出现第二套节奏。
    static let quick = feedback
    static let panel = layout

    static func resolved(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }
}

/// AppKit 控制器没有 SwiftUI environment；每次执行前直接读系统设置，
/// 用户中途切换「减少动态效果」后，下一次变化立即生效。
@MainActor
enum KOKWindowMotion {
    static var prefersReducedMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static func setFrame(of window: NSWindow, to frame: NSRect, display: Bool = true) {
        guard !prefersReducedMotion else {
            window.setFrame(frame, display: display)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = KOKMotion.layoutDuration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            context.allowsImplicitAnimation = true
            window.animator().setFrame(frame, display: display)
        }
    }
}

/// 用 `.kokAnimation(...)` 时由 modifier 自己读取减少动态效果设置，
/// 调用点只描述「哪类变化」，不再各自发明时长或决定是否响应无障碍偏好。
private struct KOKAnimationModifier<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation
    let value: Value
    let reduced: Animation?

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? reduced : animation, value: value)
    }
}

extension View {
    func kokAnimation<Value: Equatable>(
        _ animation: Animation = KOKMotion.state,
        value: Value,
        reduced: Animation? = nil
    ) -> some View {
        modifier(KOKAnimationModifier(animation: animation, value: value, reduced: reduced))
    }
}

enum KOKAccessibility {
    static func announce(_ message: String) {
        AccessibilityNotification.Announcement(message).post()
    }
}

enum KOKClipboard {
    /// 写入成功才返回 true；失败时调用方不能展示「已复制」。
    @discardableResult
    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) -> Bool {
        guard !text.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
}

// MARK: - 字阶

enum KOKType {
    static let translation = Font.system(size: 17)
    static let display = Font.system(size: 18.5, weight: .semibold)
    static let pageTitle = Font.system(size: 24, weight: .semibold)
    static let settingsLabel = Font.system(size: 13)
    static let pageSubtitle = Font.system(size: 13, weight: .regular)
    static let hero = Font.system(size: 34, weight: .bold)
    static let section = Font.system(size: 20, weight: .semibold)
    static let metric = Font.system(size: 30, weight: .semibold)
    static let title = Font.system(size: 15.5, weight: .semibold)
    static let body = Font.system(size: 14, weight: .regular)
    static let bubble = Font.system(size: 13, weight: .regular)
    static let control = Font.system(size: 12.5, weight: .semibold)
    static let label = Font.system(size: 11, weight: .medium)
    static let caption = Font.system(size: 11, weight: .regular)
    static let micro = Font.system(size: 10, weight: .semibold)
    static let mono = Font.system(size: 10, weight: .semibold, design: .monospaced)
    static let code = Font.system(size: 12, weight: .regular, design: .monospaced)
    static let hud = Font.system(size: 15.5, weight: .medium)
}

// MARK: - 固定品牌与语义色

enum KOKColor {
    // 单卡阅读使用不透明纸面，避免桌面颜色干扰；两种外观都跟随系统深浅色。
    static let readingPaper = Color(nsColor: .kokPaperTop)
    /// 对话 / 翻译 / 空态 / 错误态共用的纸面渐变端点。
    /// 浅色是暖白纸面，深色是暖石墨；两端都先铺近乎不透明的底，正文对比度不交给壁纸。
    static let panelTop = Color(nsColor: .kokPanelTop)
    static let panelBottom = Color(nsColor: .kokPanelBottom)
    /// 品牌石墨：与方案 A 的交互石墨同族，但给图标留出更亮的高光。
    static let brandStart = Color(nsColor: .kok(hex: 0x5A5D64))
    static let brandMid = Color(nsColor: .kok(hex: 0x2A2C31))
    static let brandEnd = Color(nsColor: .kok(hex: 0x0D0E10))
    static let brandShadow = Color(nsColor: .kok(hex: 0x000000, alpha: 0.32))

    static let ink = Color(nsColor: .kokInk)
    static let inkSecondary = Color(nsColor: .kokSecondaryText)
    static let inkMuted = Color(nsColor: .kokMutedText)

    static let windowFallback = Color(nsColor: .kokWindowFallback)
    static let surface = Color(nsColor: .kokSurface)
    static let surfaceSubtle = Color(nsColor: .kokSurfaceSubtle)
    /// 设置内容区的暖白纸面：上亮下略暖，和石墨玻璃 chrome 形成对照。
    static let paperTop = Color(nsColor: .kokPaperTop)
    static let paperBottom = Color(nsColor: .kokPaperBottom)

    /// chrome（设置侧栏、浮层）的文字 / 线条 / 填充：浅色为深墨、深色为浅白，随系统外观解析。
    static let chromeText = Color(nsColor: .kokChromeText)
    static let chromeTextSecondary = Color(nsColor: .kokChromeTextSecondary)
    static let chromeTextMuted = Color(nsColor: .kokChromeTextMuted)
    static let chromeHairline = Color(nsColor: .kokChromeHairline)
    static let chromeFill = Color(nsColor: .kokChromeFill)
    static let chromeFillStrong = Color(nsColor: .kokChromeFillStrong)
    /// 预览大图背后的遮罩：浅色浅一些，深色保持原来的浓度。
    static let chromeScrim = Color(nsColor: .kokChromeScrim)
    static let keycapFill = Color(nsColor: .kokKeycapFill)
    static let keycapBorder = Color(nsColor: .kokKeycapBorder)
    static let codeBackground = Color(nsColor: .kokCodeBackground)
    static let codeHeader = Color(nsColor: .kokCodeHeader)
    static let inlineCodeBackground = Color(nsColor: .kokInlineCodeBackground)
    static let inlineCodeBorder = Color(nsColor: .kokInlineCodeBorder)
    static let disabledFill = Color(nsColor: .kokDisabledFill)
    /// 对话气泡：浅色用淡墨、深色用淡白，落在同色系纸面上，随系统外观解析。
    static let bubbleFill = Color(nsColor: .kokBubbleFill)

    static let hairline = Color(nsColor: .kokHairline)
    static let borderStrong = Color(nsColor: .kokBorderStrong)
    static let windowShadow = Color(nsColor: .kokWindowShadow)
    static let cardShadow = Color(nsColor: .kokCardShadow)
    static let keycapShadow = Color(nsColor: .kokKeycapShadow)

    static let success = Color(nsColor: .kokSuccess)
    static let warning = Color(nsColor: .kokWarning)
    static let danger = Color(nsColor: .kokDanger)
    static let recording = Color(nsColor: .kokRecording)

    static let hoverFill = Color.primary.opacity(0.06)
    static let pressedFill = Color.primary.opacity(0.10)
}

// MARK: - 强调色

enum KOKAccent {
    /// 交互色本体：主按钮底色、焦点环、选中底色、原地强调。
    static var base: Color { Color(nsColor: .kokThemeAccent) }

    /// 可读性有保证的强调文字：链接、活动导航文字、tonal 按钮文字。
    static var strong: Color { Color(nsColor: .kokThemeAccentStrong) }

    /// 实心强调色上的前景色：浅色石墨配白字，深色石墨配深字。
    static var onAccent: Color { Color(nsColor: .kokThemeOnAccent) }
}

#if DEBUG
/// 动态语义色的原始 NSColor。
/// 对比度测试按指定外观解析它，不经过位图渲染，避免色彩空间转换把中间调拉亮。
enum KOKColorToken {
    static let ink = NSColor.kokInk
    static let inkSecondary = NSColor.kokSecondaryText
    static let inkMuted = NSColor.kokMutedText
    static let chromeText = NSColor.kokChromeText
    static let chromeTextSecondary = NSColor.kokChromeTextSecondary
    static let chromeTextMuted = NSColor.kokChromeTextMuted
    static let panelTop = NSColor.kokPanelTop
    static let panelBottom = NSColor.kokPanelBottom
    static let bubbleFill = NSColor.kokBubbleFill

    /// 在指定外观下把动态色解析成 sRGB。
    static func resolved(_ color: NSColor, appearance: NSAppearance.Name) -> NSColor {
        var result = color
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            result = color.usingColorSpace(.sRGB) ?? color
        }
        return result
    }
}

#endif

// MARK: - NSColor 外观与对比度辅助

private extension NSColor {
    static func kok(hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    static func kok(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    static func kok(lightHex: UInt32, darkHex: UInt32, alpha: CGFloat = 1) -> NSColor {
        kok(light: kok(hex: lightHex, alpha: alpha), dark: kok(hex: darkHex, alpha: alpha))
    }

    var kokSRGB: NSColor {
        usingColorSpace(.sRGB) ?? self
    }

    var kokLuminance: CGFloat {
        let color = kokSRGB
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.redComponent)
            + 0.7152 * linear(color.greenComponent)
            + 0.0722 * linear(color.blueComponent)
    }

    func kokContrast(with other: NSColor) -> CGFloat {
        let a = kokLuminance
        let b = other.kokLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    func kokBlended(toward other: NSColor, fraction: CGFloat) -> NSColor {
        let a = kokSRGB
        let b = other.kokSRGB
        return NSColor(
            srgbRed: a.redComponent + (b.redComponent - a.redComponent) * fraction,
            green: a.greenComponent + (b.greenComponent - a.greenComponent) * fraction,
            blue: a.blueComponent + (b.blueComponent - a.blueComponent) * fraction,
            alpha: 1
        )
    }

    /// 在不改变色相的前提下，把强调色推向黑 / 白直到文字对比度达标。
    func kokReadable(against background: NSColor, toward target: NSColor, minimum: CGFloat) -> NSColor {
        if kokContrast(with: background) >= minimum { return kokSRGB }
        for step in 1...20 {
            let candidate = kokBlended(toward: target, fraction: CGFloat(step) * 0.05)
            if candidate.kokContrast(with: background) >= minimum { return candidate }
        }
        return target.kokSRGB
    }

    static let kokInk = kok(lightHex: 0x1C1A18, darkHex: 0xF2EFEA)
    static let kokSecondaryText = kok(lightHex: 0x625D57, darkHex: 0xB3ACA4)
    static let kokMutedText = kok(lightHex: 0x6D6760, darkHex: 0xA39C94)
    static let kokWindowFallback = kok(lightHex: 0xFAF8F5, darkHex: 0x1B1917)
    static let kokSurface = kok(lightHex: 0xFCFBF9, darkHex: 0x24221F)
    static let kokSurfaceSubtle = kok(lightHex: 0xF3F0EB, darkHex: 0x1F1D1A)
    static let kokPaperTop = kok(lightHex: 0xFBFAF8, darkHex: 0x1D1B19)
    static let kokPaperBottom = kok(lightHex: 0xF4F1EC, darkHex: 0x191715)
    static let kokPanelTop = kokPaperTop
    static let kokPanelBottom = kokPaperBottom
    static let kokChromeText = kok(
        light: kok(hex: 0x1C1A18, alpha: 0.94),
        dark: kok(hex: 0xFFFFFF, alpha: 0.94)
    )
    static let kokChromeTextSecondary = kok(
        light: kok(hex: 0x625D57, alpha: 0.95),
        dark: kok(hex: 0xFFFFFF, alpha: 0.62)
    )
    static let kokChromeTextMuted = kok(
        light: kok(hex: 0x6D6760, alpha: 1.0),
        dark: kok(hex: 0xFFFFFF, alpha: 0.50)
    )
    static let kokChromeHairline = kok(
        light: kok(hex: 0x1C1A18, alpha: 0.10),
        dark: kok(hex: 0xFFFFFF, alpha: 0.12)
    )
    static let kokChromeFill = kok(
        light: kok(hex: 0x1C1A18, alpha: 0.055),
        dark: kok(hex: 0xFFFFFF, alpha: 0.10)
    )
    static let kokChromeFillStrong = kok(
        light: kok(hex: 0x1C1A18, alpha: 0.10),
        dark: kok(hex: 0xFFFFFF, alpha: 0.16)
    )
    static let kokChromeScrim = kok(
        light: kok(hex: 0x000000, alpha: 0.30),
        dark: kok(hex: 0x000000, alpha: 0.55)
    )
    static let kokBubbleFill = kok(
        light: kok(hex: 0x1C1A18, alpha: 0.065),
        dark: kok(hex: 0xFFFFFF, alpha: 0.085)
    )
    static let kokKeycapFill = kok(lightHex: 0xFFFFFF, darkHex: 0x2B2825)
    static let kokKeycapBorder = kok(lightHex: 0x1C1A18, darkHex: 0xF6F0E8, alpha: 0.14)
    static let kokCodeBackground = kok(lightHex: 0xF3F0EB, darkHex: 0x1B1917)
    static let kokCodeHeader = kok(lightHex: 0xEDE9E3, darkHex: 0x211F1C)
    static let kokInlineCodeBackground = kok(lightHex: 0xF1EDE7, darkHex: 0x2C2824)
    static let kokInlineCodeBorder = kok(lightHex: 0x1C1A18, darkHex: 0xF6F0E8, alpha: 0.08)
    static let kokDisabledFill = kok(lightHex: 0xE4E0DA, darkHex: 0x35312C)

    static let kokHairline = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.kok(hex: 0xF6F0E8, alpha: 0.10)
            : NSColor.kok(hex: 0x1C1A18, alpha: 0.085)
    }
    static let kokBorderStrong = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.kok(hex: 0xF6F0E8, alpha: 0.18)
            : NSColor.kok(hex: 0x1C1A18, alpha: 0.16)
    }
    static let kokWindowShadow = NSColor(name: nil) { appearance in
        NSColor.kok(hex: 0x000000, alpha: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.38 : 0.16)
    }
    static let kokCardShadow = NSColor(name: nil) { appearance in
        NSColor.kok(hex: 0x000000, alpha: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.28 : 0.055)
    }
    static let kokKeycapShadow = NSColor(name: nil) { appearance in
        NSColor.kok(hex: 0x000000, alpha: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.22 : 0.07)
    }

    static let kokSuccess = kok(lightHex: 0x167A41, darkHex: 0x3DD68C)
    static let kokWarning = kok(lightHex: 0x9A5B00, darkHex: 0xFFB84D)
    static let kokDanger = kok(lightHex: 0xD92D20, darkHex: 0xFF6B6B)
    static let kokRecording = kok(lightHex: 0xFF3B30, darkHex: 0xFF453A)

    /// 交互强调色：原生石墨。录音红只保留在 kokRecording / danger 里；品牌 K 已改用石墨。
    static let kokThemeAccent = kok(lightHex: 0x1F1F21, darkHex: 0xE6E6EA)

    /// 石墨强调色上的前景色，保证深色模式下浅底仍可读。
    static let kokThemeOnAccent = kok(
        light: kok(hex: 0xFFFFFF),
        dark: kok(hex: 0x141416)
    )

    static let kokThemeAccentStrong: NSColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        var accent = NSColor.kokThemeAccent
        appearance.performAsCurrentDrawingAppearance {
            accent = NSColor.kokThemeAccent.usingColorSpace(.sRGB) ?? NSColor.kokThemeAccent
        }
        let background = isDark ? NSColor.kok(hex: 0x24221F) : NSColor.kok(hex: 0xFCFBF9)
        return accent.kokReadable(
            against: background,
            toward: isDark ? .white : .black,
            minimum: 5.5
        )
    }
}

// MARK: - 环境与玻璃材质

private struct KOKSettingsFlatKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 设置窗口内的分组卡片走「纸面平铺」而不是悬浮卡片；弹窗默认仍用卡片。
    var kokSettingsFlat: Bool {
        get { self[KOKSettingsFlatKey.self] }
        set { self[KOKSettingsFlatKey.self] = newValue }
    }
}

/// 自适应玻璃：浅色外观是暖白纸面，深色是石墨；两种外观都先铺近乎不透明的底，
/// 玻璃只负责透光与高光，文字对比度不交给壁纸。
struct KOKChromeGlassBackground: View {
    var cornerRadius: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = colorScheme == .dark
        let increased = contrast == .increased
        ZStack {
            // 先铺近乎不透明的纸面底：glassEffect 的 tint 只是染色，桌面一变整块就会失真。
            // 玻璃只负责透光与高光，不再决定可读性。
            shape.fill(
                LinearGradient(
                    colors: isDark
                        ? [
                            Color(nsColor: .kok(hex: 0x25282E)).opacity(reduceTransparency ? 1 : 0.95),
                            Color(nsColor: .kok(hex: 0x111317)).opacity(reduceTransparency ? 1 : 0.97),
                        ]
                        : [
                            KOKColor.paperTop.opacity(reduceTransparency ? 1 : 0.94),
                            KOKColor.paperBottom.opacity(reduceTransparency ? 1 : 0.96),
                        ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            if !reduceTransparency {
                if #available(macOS 26.0, *) {
                    shape
                        .fill(Color.black.opacity(0.001))
                        .glassEffect(
                            .regular.tint(isDark ? Color.black.opacity(0.52) : Color.white.opacity(0.65)),
                            in: shape
                        )
                } else {
                    shape.fill(.ultraThinMaterial)
                }
            }
            shape.fill(
                LinearGradient(
                    colors: isDark
                        ? [Color.white.opacity(0.10), Color.black.opacity(0.18)]
                        : [Color.white.opacity(0.35), Color.black.opacity(0.035)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            shape.strokeBorder(
                isDark
                    ? Color.white.opacity(increased ? 0.48 : 0.16)
                    : Color(nsColor: .kok(hex: 0x1C1A18)).opacity(increased ? 0.34 : 0.10),
                lineWidth: increased ? 1.5 : 1
            )
        }
    }
}

/// 对话主面板：浅色用暖白纸面、深色用暖石墨，先用近乎不透明的底锚定明暗，
/// 再让玻璃只提供轻微的透光与高光。对话、翻译、空态与错误态都用它，切换动作不跳色。
///
/// macOS 26 的 `glassEffect` 的 tint 只是染色，不是一块深色板：背后的桌面一浅，
/// 整块面板就会偏色或被洗掉对比度。所以这里不能只调 tint；必须先铺自己的纸面底，
/// 玻璃不再决定正文的可读性。
struct KOKChatPanelBackground: View {
    var cornerRadius: CGFloat = KOKRadius.window
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = colorScheme == .dark
        let increased = contrast == .increased
        ZStack {
            if !reduceTransparency {
                if #available(macOS 26.0, *) {
                    shape
                        .fill(Color.black.opacity(0.001))
                        .glassEffect(
                            .regular.tint(isDark ? Color.black.opacity(0.58) : Color.white.opacity(0.40)),
                            in: shape
                        )
                } else {
                    shape.fill(.ultraThinMaterial)
                }
            }

            // 动态纸面：无论桌面是纯白还是深色，正文都落在这块自带明暗的纸上。
            shape.fill(
                LinearGradient(
                    colors: [
                        KOKColor.panelTop.opacity(reduceTransparency ? 1 : 0.96),
                        KOKColor.panelBottom.opacity(reduceTransparency ? 1 : 0.97),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            // 薄薄一层顶部高光；玻璃感来自边缘，而不是让壁纸决定对比度。
            shape.fill(
                LinearGradient(
                    colors: isDark
                        ? [Color.white.opacity(0.05), Color.clear, Color.black.opacity(0.10)]
                        : [Color.white.opacity(0.28), Color.clear, Color.black.opacity(0.025)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            shape.strokeBorder(
                isDark
                    ? Color.white.opacity(increased ? 0.42 : 0.14)
                    : Color(nsColor: .kok(hex: 0x1C1A18)).opacity(increased ? 0.32 : 0.10),
                lineWidth: increased ? 1.5 : 1
            )
        }
    }
}

/// 暖白玻璃：语音 HUD 用，避免深色 chrome 上再叠一块灰玻璃。
struct KOKWarmGlassBackground: View {
    var cornerRadius: CGFloat = 24
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = colorScheme == .dark
        let increased = contrast == .increased
        ZStack {
            // 深色分支同样要先铺底：只靠 tint 的玻璃在浅色桌面上会把 HUD 文字洗掉。
            shape.fill(
                LinearGradient(
                    colors: isDark
                        ? [KOKColor.surface.opacity(reduceTransparency ? 1 : 0.92), KOKColor.paperBottom.opacity(reduceTransparency ? 1 : 0.94)]
                        : [KOKColor.paperTop.opacity(reduceTransparency ? 1 : 0.92), KOKColor.paperBottom.opacity(reduceTransparency ? 1 : 0.86)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            if !reduceTransparency {
                if #available(macOS 26.0, *) {
                    shape
                        .fill(Color.black.opacity(0.001))
                        .glassEffect(
                            .regular.tint(isDark ? Color.black.opacity(0.28) : Color.white.opacity(0.72)),
                            in: shape
                        )
                } else {
                    shape.fill(.ultraThinMaterial)
                }
            }
            shape.fill(
                LinearGradient(
                    colors: isDark
                        ? [Color.white.opacity(0.08), Color.black.opacity(0.22)]
                        : [KOKColor.paperTop.opacity(0.92), KOKColor.paperBottom.opacity(0.86)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            shape.strokeBorder(
                isDark
                    ? Color.white.opacity(increased ? 0.35 : 0.16)
                    : Color.white.opacity(increased ? 1.0 : 0.75),
                lineWidth: increased ? 1.5 : 1
            )
        }
    }
}

// MARK: - 小零件

struct KOKBrandMark: View {
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .fill(
                    LinearGradient(
                        gradient: Gradient(stops: [
                            .init(color: KOKColor.brandStart, location: 0),
                            .init(color: KOKColor.brandMid, location: 0.45),
                            .init(color: KOKColor.brandEnd, location: 1),
                        ]),
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: max(0.5, size * 0.025))
                )
            if let logo = NSImage(named: "KOKMark") {
                Image(nsImage: logo)
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.66, height: size * 0.64)
            } else {
                Image(systemName: "waveform").font(.system(size: size * 0.55, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: KOKColor.brandShadow, radius: size * 0.16, y: size * 0.05)
        .accessibilityLabel("KoK")
    }
}

struct KOKKeyCap: View {
    enum Size {
        case regular
        case large
    }

    let text: String
    var size: Size = .regular

    var body: some View {
        Text(text)
            .font(.system(size: size == .large ? 10.5 : 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(KOKColor.ink)
            .padding(.horizontal, size == .large ? 7 : 5)
            .frame(minWidth: size == .large ? 24 : 18, minHeight: size == .large ? 24 : 18)
            .background(KOKColor.keycapFill, in: RoundedRectangle(cornerRadius: KOKRadius.keycap, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: KOKRadius.keycap, style: .continuous)
                    .stroke(KOKColor.keycapBorder, lineWidth: 1)
            )
            .shadow(color: KOKColor.keycapShadow, radius: 0, y: 0.7)
            .accessibilityHidden(true)
    }
}

struct KOKShortcutKeys: View {
    let shortcut: String
    var size: KOKKeyCap.Size = .regular

    var body: some View {
        Group {
            if shortcut.isEmpty || shortcut == "未设置" {
                Text(shortcut.isEmpty ? "—" : shortcut)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkMuted)
            } else {
                HStack(spacing: 4) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                        KOKKeyCap(text: part, size: size)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shortcut.isEmpty || shortcut == "未设置" ? "快捷键未设置" : "快捷键 \(shortcut)")
    }

    private var parts: [String] {
        var remaining = Array(shortcut)
        let modifiers: Set<Character> = ["⌃", "⌥", "⇧", "⌘"]
        var result: [String] = []
        while let first = remaining.first, modifiers.contains(first) {
            result.append(String(first))
            remaining.removeFirst()
        }
        if !remaining.isEmpty {
            result.append(String(remaining))
        }
        return result.isEmpty ? [shortcut] : result
    }
}

/// 设置页快捷键录制器的标签：静置只显示单层键帽，不包外框；
/// 录制时改用强调文字和一个录制圆点，清楚区分「等待输入」。
struct KOKShortcutRecorderLabel: View {
    let shortcut: String
    let isRecording: Bool
    let recordingTitle: String

    var body: some View {
        if isRecording {
            HStack(spacing: 6) {
                Circle()
                    .fill(KOKColor.recording)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)

                Text(recordingTitle)
                    .font(KOKType.settingsLabel.weight(.medium))
                    .foregroundStyle(KOKAccent.strong)
                    .lineLimit(1)
            }
        } else {
            KOKShortcutKeys(shortcut: shortcut)
        }
    }
}

struct KOKWaveform: View {
    let level: CGFloat
    var bars: Int = 5
    var barWidth: CGFloat = 3
    var maxHeight: CGFloat = 26
    var spacing: CGFloat = 3
    var color: Color?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(0..<bars, id: \.self) { index in
                Capsule()
                    .fill(color ?? KOKAccent.strong)
                    .frame(width: barWidth, height: barHeight(index))
                    .animation(reduceMotion ? nil : KOKMotion.feedback, value: level)
            }
        }
        .frame(height: maxHeight)
        .accessibilityHidden(true)
    }

    private func barHeight(_ index: Int) -> CGFloat {
        let center = CGFloat(max(bars - 1, 1)) / 2
        let distance = abs(CGFloat(index) - center) / center
        let centerBoost = 1 - 0.62 * distance
        let alternation: CGFloat = index % 2 == 0 ? 0.90 : 1.0
        let clamped = min(1, max(0, level))
        return max(4, maxHeight * centerBoost * alternation * max(0.18, clamped))
    }
}

// MARK: - 按钮样式

struct KOKTonalButtonStyle: ButtonStyle {
    var compact = true

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, compact: compact)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        let compact: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(KOKType.label.weight(.semibold))
                .foregroundStyle(KOKColor.ink)
                .padding(.horizontal, compact ? 8 : 12)
                .frame(height: compact ? 26 : 32)
                .background(
                    KOKColor.ink.opacity(configuration.isPressed ? 0.14 : (hovering ? 0.10 : 0.065)),
                    in: RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous)
                        .stroke(KOKColor.hairline, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: KOKRadius.chip, style: .continuous))
                .onHover { if hovering != $0 { hovering = $0 } }
                .kokAnimation(KOKMotion.feedback, value: hovering)
                .kokAnimation(KOKMotion.feedback, value: configuration.isPressed)
        }
    }
}

struct KOKPrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 31

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, height: height)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        let height: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(KOKType.label.weight(.semibold))
                .foregroundStyle(KOKAccent.onAccent)
                .padding(.horizontal, 13)
                .frame(height: height)
                .background(
                    KOKAccent.base.opacity(configuration.isPressed ? 0.82 : 1),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(KOKAccent.onAccent.opacity(0.16), lineWidth: 1)
                )
                .brightness(hovering ? 0.025 : 0)
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .onHover { if hovering != $0 { hovering = $0 } }
                .opacity(isEnabled ? 1 : 0.45)
                .kokAnimation(KOKMotion.feedback, value: hovering)
                .kokAnimation(KOKMotion.feedback, value: configuration.isPressed)
                .kokAnimation(KOKMotion.feedback, value: isEnabled)
        }
    }
}

struct KOKSubtleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(KOKType.label.weight(.medium))
                .foregroundStyle(KOKColor.ink)
                .padding(.horizontal, 13)
                .frame(height: 31)
                .background(
                    configuration.isPressed
                        ? KOKColor.surfaceSubtle
                        : (hovering ? KOKColor.hoverFill : KOKColor.surface),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(hovering ? KOKColor.borderStrong : KOKColor.hairline, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .onHover { if hovering != $0 { hovering = $0 } }
                .opacity(isEnabled ? 1 : 0.45)
                .kokAnimation(KOKMotion.feedback, value: hovering)
                .kokAnimation(KOKMotion.feedback, value: configuration.isPressed)
                .kokAnimation(KOKMotion.feedback, value: isEnabled)
        }
    }
}

/// 设置页快捷键录制器的交互外壳：常驻态没有外框，悬停 / 按下只铺一层淡底，
/// 键盘聚焦时才出现强调色焦点环；录制态用淡强调底衬托标签。
/// 面板不使用这个样式，保持自己的按钮外观。
struct KOKShortcutRecorderButtonStyle: ButtonStyle {
    var isRecording = false
    var isFocused = false

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, isRecording: isRecording, isFocused: isFocused)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        let isRecording: Bool
        let isFocused: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        private var fill: Color {
            if isRecording {
                return KOKAccent.base.opacity(configuration.isPressed ? 0.20 : (hovering ? 0.16 : 0.11))
            }
            if configuration.isPressed { return KOKColor.pressedFill }
            return hovering ? KOKColor.hoverFill : .clear
        }

        var body: some View {
            configuration.label
                .padding(.horizontal, 8)
                .frame(minHeight: 30)
                .background(fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    if isFocused {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(KOKAccent.base, lineWidth: 2)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onHover { if hovering != $0 { hovering = $0 } }
                .opacity(isEnabled ? 1 : 0.45)
                .kokAnimation(KOKMotion.feedback, value: hovering)
                .kokAnimation(KOKMotion.feedback, value: configuration.isPressed)
                .kokAnimation(KOKMotion.feedback, value: isFocused)
                .kokAnimation(KOKMotion.feedback, value: isRecording)
        }
    }
}

struct KOKSendButtonStyle: ButtonStyle {
    let isActive: Bool

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, isActive: isActive)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        let isActive: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isActive ? KOKAccent.onAccent : KOKColor.inkSecondary.opacity(0.55))
                .frame(width: 30, height: 30)
                .background(
                    (isActive ? KOKAccent.base : KOKColor.disabledFill),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(isActive ? KOKAccent.onAccent.opacity(0.12) : .clear, lineWidth: 1)
                )
                .opacity(configuration.isPressed ? 0.84 : 1)
                .brightness(isActive && hovering ? 0.03 : 0)
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .onHover { if hovering != $0 { hovering = $0 } }
                .kokAnimation(KOKMotion.feedback, value: hovering)
                .kokAnimation(KOKMotion.feedback, value: configuration.isPressed)
                .kokAnimation(KOKMotion.state, value: isActive)
        }
    }
}

// MARK: - 共用表面

extension View {
    func kokCard(padding: CGFloat = 16) -> some View {
        self
            .padding(padding)
            .background(KOKColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(KOKColor.hairline, lineWidth: 1)
            )
            .shadow(color: KOKColor.cardShadow, radius: 10, y: 3)
    }
}
