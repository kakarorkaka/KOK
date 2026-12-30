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
    static func renderActions(folder: String) {
        let model = ActionWorkspace()
        model.input = ActionInput(text: "确认设计稿\n\n整理素材\n确认设计稿\n发出邀请")
        model.query = "去空行、去重、加序号"
        guard let recipe = model.temporary, recipe.isLocal else { return }
        let view = ActionWorkspaceView(model: model, close: {}, settings: { _ in }, replace: {})
        renderInWindow(view, size: NSSize(width: 480, height: 390), to: folder + "/command.png")
        model.execute(recipe, adHoc: true)
        renderInWindow(view, size: NSSize(width: 480, height: 320), to: folder + "/result.png")
        var draft = recipe
        draft.name = "整理待办"
        let context = ActionEditorContext(action: draft, isNew: true, title: "存为我的动作", subtitle: "下次选中文字就能用。原文与处理结果不会保存。")
        renderInWindow(ActionEditorSheet(context: context, onSaved: { _ in }), size: NSSize(width: 580, height: 552), to: folder + "/editor.png")
    }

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
        // 模型配置页最长：额外出一张长图，方便一次看完所有分组。
        SettingsRouter.shared.tab = .models
        let tallSize = NSSize(width: settingsSize.width, height: 2600)
        renderInWindow(
            SettingsView().frame(width: tallSize.width, height: tallSize.height),
            size: tallSize,
            to: "/tmp/kok-preview-settings-models-tall.png"
        )
        SettingsRouter.shared.tab = .general

        // 截图标注工具条与应用外观一致。
        let toolbar = ScreenshotToolbarView(model: ScreenshotToolbarModel())
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(KOKColor.readingPaper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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

        let onboarding = OnboardingView(onOpenSettings: { _ in }, onDismiss: {}, onTrySample: {})
        render(onboarding, size: OnboardingCopy.windowSize, to: "/tmp/kok-preview-onboarding.png")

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
