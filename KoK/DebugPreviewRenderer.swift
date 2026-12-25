//
//  DebugPreviewRenderer.swift
//  KoK
//
//  仅供 DEBUG：离屏渲染设置页、弹窗与首次引导，方便在没有录屏权限时检查布局。
//

#if DEBUG
import AppKit
import SwiftUI

@MainActor
enum DebugPreviewRenderer {
    static func renderSettingsAndOnboarding() {
        let settingsSize = NSSize(
            width: KOKSettingsWindow.defaultWidth,
            height: KOKSettingsWindow.defaultHeight
        )
        for tab in SettingsTab.allCases {
            SettingsRouter.shared.tab = tab
            renderInWindow(
                SettingsView().frame(width: settingsSize.width, height: settingsSize.height),
                size: settingsSize,
                to: "/tmp/kok-preview-settings-\(tab.rawValue).png"
            )
        }
        SettingsRouter.shared.tab = .general
        renderInWindow(
            SettingsPage("提示词", subtitle: "系统提示词通常不用改") {
                PromptSettingsContent()
            }
            .frame(width: settingsSize.width, height: settingsSize.height),
            size: settingsSize,
            to: "/tmp/kok-preview-settings-advanced-prompts.png"
        )
        // 「高级」分段连同上方的分段选择器一起看，单独页面看不出导航是否对齐。
        for section in AdvancedSettingsSection.allCases {
            SettingsRouter.shared.advancedSection = section
            SettingsRouter.shared.tab = .advanced
            renderInWindow(
                SettingsView().frame(width: settingsSize.width, height: settingsSize.height),
                size: settingsSize,
                to: "/tmp/kok-preview-settings-advanced-\(section.rawValue)-nav.png"
            )
        }
        SettingsRouter.shared.tab = .profile
        let narrowSize = NSSize(
            width: KOKSettingsWindow.minWidth,
            height: KOKSettingsWindow.minHeight
        )
        renderInWindow(
            SettingsView().frame(width: narrowSize.width, height: narrowSize.height),
            size: narrowSize,
            to: "/tmp/kok-preview-settings-profile-narrow.png"
        )
        let tallProfileSize = NSSize(width: settingsSize.width, height: 1600)
        renderInWindow(
            SettingsView().frame(width: tallProfileSize.width, height: tallProfileSize.height),
            size: tallProfileSize,
            to: "/tmp/kok-preview-settings-profile-tall.png"
        )
        SettingsRouter.shared.advancedSection = .voice
        SettingsRouter.shared.tab = .general

        // 截图标注工具条：独立浮层，强制浅色。
        let toolbar = ScreenshotToolbarView(model: ScreenshotToolbarModel())
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        let toolbarHost = NSHostingView(rootView: toolbar)
        toolbarHost.layoutSubtreeIfNeeded()
        let toolbarFitted = toolbarHost.fittingSize
        render(
            toolbar,
            size: NSSize(
                width: max(320, toolbarFitted.width),
                height: max(40, toolbarFitted.height)
            ),
            to: "/tmp/kok-preview-screenshot-toolbar.png"
        )

        let addSheet = AddProviderSheet(
            initialTemplate: ProviderCatalog.all.first { $0.name == "DeepSeek" },
            onAdd: { _ in }
        )
        let addHost = NSHostingView(rootView: addSheet)
        addHost.layoutSubtreeIfNeeded()
        render(
            addSheet,
            size: NSSize(width: 470, height: max(420, addHost.fittingSize.height)),
            to: "/tmp/kok-preview-add-provider.png"
        )

        let onboarding = OnboardingView(onOpenSettings: { _ in }, onDismiss: {})
            .fixedSize(horizontal: false, vertical: true)
        let host = NSHostingView(rootView: onboarding)
        host.layoutSubtreeIfNeeded()
        let fitted = host.fittingSize
        let size = NSSize(width: 380, height: max(240, fitted.height))
        render(onboarding, size: size, to: "/tmp/kok-preview-onboarding.png")

        let hudModel = VoiceTypingHUDModel()
        hudModel.phase = .listening
        hudModel.targetAppName = "备忘录"
        hudModel.finishHint = "松开后落入当前光标"
        let hudVoice = VoiceInputService()
        hudVoice.debugConfigure(transcript: "这个 API 的 error 怎么解？", level: 0.62)
        let hudHost = NSHostingView(rootView: VoiceTypingHUDView(model: hudModel, voice: hudVoice))
        hudHost.layoutSubtreeIfNeeded()
        render(
            VoiceTypingHUDView(model: hudModel, voice: hudVoice),
            size: NSSize(
                width: VoiceTypingHUDMetrics.width,
                height: max(VoiceTypingHUDMetrics.minHeight, hudHost.fittingSize.height)
            ),
            to: "/tmp/kok-preview-hud.png"
        )

        let longHudModel = VoiceTypingHUDModel()
        longHudModel.phase = .listening
        longHudModel.targetAppName = "备忘录"
        longHudModel.finishHint = "松开后落入当前光标"
        let longHudVoice = VoiceInputService()
        longHudVoice.debugConfigure(
            transcript: String(
                repeating: "这是一段较长的实时转写示例，用来检查语音输入的预览框会不会随内容长高，并在更长的转写里显示更多行。",
                count: 6
            ),
            level: 0.62
        )
        let longHUDHost = NSHostingView(rootView: VoiceTypingHUDView(model: longHudModel, voice: longHudVoice))
        longHUDHost.layoutSubtreeIfNeeded()
        let longHUDHeight = max(VoiceTypingHUDMetrics.minHeight, longHUDHost.fittingSize.height)
        render(
            VoiceTypingHUDView(model: longHudModel, voice: longHudVoice),
            size: NSSize(width: VoiceTypingHUDMetrics.width, height: longHUDHeight),
            to: "/tmp/kok-preview-hud-long.png"
        )
    }

    private static func render<V: View>(_ view: V, size: NSSize, to path: String) {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
    }

    private static func renderInWindow<V: View>(_ view: V, size: NSSize, to path: String) {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()

        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        hosting.layoutSubtreeIfNeeded()

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            window.close()
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
        window.orderOut(nil)
        window.close()
    }
}
#endif
