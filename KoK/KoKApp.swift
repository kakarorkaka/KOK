//
//  KoKApp.swift
//  KoK
//
//  Created by Kakar on 2025/12/3.
//

import SwiftUI
import HotKey
import Sparkle
import ServiceManagement
import ApplicationServices
import Darwin

@main
struct KoKApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    var body: some Scene {
        Settings {
            SettingsView()
        }
        .defaultSize(
            width: KOKSettingsWindow.defaultWidth,
            height: KOKSettingsWindow.defaultHeight
        )
        // 系统默认的 Settings 场景窗口是标准标题栏，和我们自定义的全尺寸 chrome 不一致。
        // 把 App 菜单里的「设置…」/⌘, 指到同一个自定义窗口，避免出现两套设置界面。
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    appDelegate.showSettings(tab: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate, SPUStandardUserDriverDelegate, NSWindowDelegate {

    var statusItem: NSStatusItem?
    /// Sparkle 更新器：负责后台检查、下载、验签和安装。
    /// 用 lazy 是因为 userDriverDelegate 要传 self。
    private lazy var updaterController = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: nil,
        userDriverDelegate: self
    )
    private var updaterObservers: [NSObjectProtocol] = []
    /// 后台检查发现的新版本：菜单栏 App 没有窗口可弹提示，
    /// 所以先记下来，把状态栏菜单项换成「安装更新 x.y…」，等用户点开菜单再展示。
    private var pendingUpdateVersion: String?
    /// 主线程心跳（见 Diagnostics.heartbeat）：界面冻住时它会停止更新
    private var heartbeatTimer: Timer?
    private var settingsWindow: NSWindow?
    private var settingsCloseObserver: NSObjectProtocol?
    private var onboardingWindow: NSWindow?
    private var isActionPreview: Bool { ["Translator-App.KoK.ActionPreview", KoKStorage.creatorPreviewID].contains(Bundle.main.bundleIdentifier ?? "") }
    #if DEBUG
    private var debugRenderObserver: NSObjectProtocol?
    #endif
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        KOKAppearance.saved().apply()
        // 1. 引擎配置必须立刻加载：它负责把旧版扁平结构迁移成「服务商 → 模型」，
        //    越早跑越不容易和用户的首次操作撞上。实测耗时 < 10ms。
        _ = EngineManager.shared
        VoiceDictionaryStore.shared.seedStarterTermsIfNeeded()

        // 开发用：KOK_EVAL_MANIFEST 指定清单时只跑离线评测，不启动快捷键/状态栏。
        if VoiceEvaluationRunner.isRequested {
            Task { @MainActor in
                let code = await VoiceEvaluationRunner.run()
                exit(code)
            }
            return
        }

        #if DEBUG
        if let folder = ProcessInfo.processInfo.environment["KOK_ACTION_PREVIEW_DIR"] {
            Task { @MainActor in
                DebugPreviewRenderer.renderActions(folder: folder)
                exit(0)
            }
            return
        }
        // 开发用：离屏渲染界面截图，不启动快捷键 / 状态栏，便于在无录屏权限时做视觉回归。
        if ProcessInfo.processInfo.environment["KOK_DEBUG_RENDER"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 650_000_000)
                if ProcessInfo.processInfo.environment["KOK_DEBUG_DARK"] == "1" {
                    NSApp.appearance = NSAppearance(named: .darkAqua)
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
                ChatPanelController.shared.debugRenderPreview()
                DebugPreviewRenderer.renderSettingsAndOnboarding()
                exit(0)
            }
            return
        }
        #endif
        
        // 1.5 使用数据：只记动作类型 / 耗时 / App 类别，只写本机、不上传。
        //    先清掉保留期之外的历史，再记一次启动。设置里可以一键关闭并清空。
        let usage = UsageMetricsStore.shared
        usage.prune()
        usage.record(.appLaunched)
        usage.notePermissionStates(
            accessibility: Permissions.accessibilityTrusted,
            microphone: Permissions.microphoneGranted,
            screenRecording: Permissions.screenRecordingGranted
        )

        PointedSelection.shared.start()

        // 2. 注册全局快捷键（每个动作一个）
        //   ⌘2 = 抓取选中内容 → 按当前动作立即处理
        //   ⌘3 = 点按打开面板问答 / 按住说话
        HotKeyManager.shared.handlers[.translate] = {
            ChatPanelController.shared.triggerTransform()
        }
        // 合并键：点按打开，按住说话
        HotKeyManager.shared.handlers[.chat] = {
            ChatPanelController.shared.chatKeyDown()
        }
        HotKeyManager.shared.releaseHandlers[.chat] = {
            ChatPanelController.shared.chatKeyUp()
        }
        HotKeyManager.shared.handlers[.screenshot] = {
            ChatPanelController.shared.captureScreenshot()
        }
        // 可选的朗读快捷键。与 ⌘2 共用同一套选区抓取（模拟 ⌘C），
        // 不打开面板、不调用模型；再按一次停止。
        HotKeyManager.shared.handlers[.speak] = {
            ChatPanelController.shared.pronounceSelection()
        }

        // Fn 是单独监听的（Carbon 不能注册纯 Fn 键）。默认开启，可在设置里关。
        // VoiceShortcutManager 统一分发点按听写与长按指令，复用提问面板的选区和录音流程。
        VoiceShortcutManager.shared.start()
        let actionKeys = ActionHotKeys.shared
        HotKeyManager.shared.actionShortcutOwner = { actionKeys.owner(of: $0) }
        HotKeyManager.shared.actionPauseChanged = { actionKeys.setPaused($0) }
        actionKeys.voiceDown = { VoiceTypingController.shared.actionDown($0) }
        actionKeys.voiceUp = { VoiceTypingController.shared.actionUp($0) }
        actionKeys.voiceCancel = { VoiceTypingController.shared.cancelAction($0) }
        actionKeys.beginContextHold = { id in ActionPanelController.shared.invoke(id: id, holding: true) }
        actionKeys.endContextHold = { cancelled in ActionPanelController.shared.releaseHold(cancelled: cancelled) }
        actionKeys.start { id in ActionPanelController.shared.invoke(id: id) }
        ActionPanelController.shared.openSettings = { [weak self] draft in
            if let draft { SettingsRouter.shared.actionDraft = draft }
            self?.openActionsSettings()
        }
        ChatPanelController.shared.onWillShow = { ActionPanelController.shared.hideWindow() }
        
        // 2.5 主线程心跳：每秒一次，冻住时文件停更，便于事后定位
        Diagnostics.heartbeat()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            Diagnostics.heartbeat()
        }
        
        // 面板里的「去设置」（错误条 / 空态）由这里接上
        ChatPanelController.shared.onOpenSettings = { [weak self] tab in
            self?.showSettings(tab: tab)
        }
        
        // 2.8 自动更新：把「设置」里的开关同步给 Sparkle，并接上「检查更新」请求。
        if !isActionPreview { connectUpdater() }

        setupStatusBar()
        VoiceInputService.prewarmVoiceModel(localeIdentifier: EngineManager.shared.voiceLocale)
        StatusToast.shared.anchor = { [weak self] in self?.statusItem?.button }
        if Bundle.main.bundleIdentifier == KoKStorage.creatorPreviewID {
            openActionsSettings()
        } else if isActionPreview {
            openActionsSettings()
        } else {
            showOnboardingIfNeeded()
        }

        finishLaunch()
    }

    private func connectUpdater() {
        updaterController.updater.automaticallyChecksForUpdates = UpdaterBridge.automaticChecksEnabled
        updaterObservers.append(
            NotificationCenter.default.addObserver(
                forName: UpdaterBridge.checkRequested,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.updaterController.checkForUpdates(nil)
            }
        )
        updaterObservers.append(
            NotificationCenter.default.addObserver(
                forName: UpdaterBridge.automaticChecksChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.updaterController.updater.automaticallyChecksForUpdates =
                    UpdaterBridge.automaticChecksEnabled
            }
        )

    }

    private func finishLaunch() {
        // 4. 面板预热：面板是「预创建 + 只做 Show/Hide」，
        //    创建一次实测约 400ms，之后唤出只要几毫秒。
        //    放到启动完成之后再异步做，状态栏就不会被这段开销拖慢；
        //    等用户第一次按下快捷键时，面板早已就绪。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            _ = ChatPanelController.shared
            _ = VoiceTypingController.shared
        }
        
        #if DEBUG
        // 调试用：post 这个通知即可把面板离屏渲染成 PNG，不依赖截图权限。
        debugRenderObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.kok.debug.renderPreview"),
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                ChatPanelController.shared.debugRenderPreview()
            }
        }
        
        #endif
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        PointedSelection.shared.stop()
        // 退出时把还在撤销窗口里的清空落地，否则那批图片文件会永久残留
        ResultStore.shared.finalizePendingClear()
        updaterObservers.forEach(NotificationCenter.default.removeObserver)
        if let observer = settingsCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            settingsCloseObserver = nil
        }
    }
    
    func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        
        guard let button = statusItem?.button else {
            return
        }
        
        // 菜单栏使用与「语音」页一致的波形图标，模板渲染自动适配深浅色
        let icon = NSImage(systemSymbolName: "waveform", accessibilityDescription: "KoK")
        icon?.isTemplate = true
        button.image = icon
        
        button.action = #selector(mouseClickHandler)
        button.target = self
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }
    
    @objc func mouseClickHandler(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        
        if event.type == .rightMouseUp {
            let menu = NSMenu()
            let actionMenu = NSMenuItem(title: "动作菜单…", action: #selector(openActionMenu), keyEquivalent: "")
            actionMenu.target = self
            menu.addItem(actionMenu)
            let manage = NSMenuItem(title: "管理动作…", action: #selector(openActionsSettings), keyEquivalent: "")
            manage.target = self
            menu.addItem(manage)
            menu.addItem(.separator())
            
            let chatItem = NSMenuItem(title: "打开提问", action: #selector(openChat), keyEquivalent: "")
            menu.addItem(chatItem)
            
            if ChatPanelController.shared.hasScreenshotClipboardRestore {
                let restoreItem = NSMenuItem(
                    title: "恢复原剪贴板",
                    action: #selector(restoreScreenshotClipboard),
                    keyEquivalent: ""
                )
                restoreItem.target = self
                menu.addItem(restoreItem)
            }

            menu.addItem(NSMenuItem.separator())
            
            let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
            menu.addItem(settingsItem)
            
            let voiceItem = NSMenuItem(title: "语音设置…", action: #selector(openVoiceSettings), keyEquivalent: "")
            menu.addItem(voiceItem)

            menu.addItem(NSMenuItem.separator())
            
            let launchItem = NSMenuItem(title: "开机自启动", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
            launchItem.state = isLaunchAtLoginEnabled() ? .on : .off
            menu.addItem(launchItem)
            
            let updateTitle = pendingUpdateVersion.map { "安装更新 \($0)…" } ?? "检查更新…"
            let updateItem = NSMenuItem(
                title: updateTitle,
                action: #selector(checkForUpdates),
                keyEquivalent: ""
            )
            if !isActionPreview { menu.addItem(updateItem) }

            menu.addItem(NSMenuItem.separator())
            menu.addItem(NSMenuItem(title: "退出", action: #selector(quitApp), keyEquivalent: "q"))
            statusItem?.menu = menu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
        } else {
            // 左键 → 打开设置；打开提问仍在右键菜单和全局快捷键里
            showSettings(tab: nil)
        }
    }
    
    /// 独立窗口在切换到系统设置时仍保留进度，不置顶遮挡授权开关。
    private func showOnboardingIfNeeded() {
        SettingsRouter.shared.showGuide = { [weak self] in self?.showOnboarding() }
        guard !UserDefaults.standard.bool(forKey: "onboarding_shown") else { return }
        showOnboarding()
    }

    private func showOnboarding() {
        if let window = onboardingWindow {
            bringSettingsToFront(window)
            return
        }
        let guide = OnboardingView(
            onOpenSettings: { [weak self] tab in
                self?.onboardingWindow?.close()
                self?.showSettings(tab: tab)
            },
            onDismiss: { [weak self] in self?.onboardingWindow?.close() },
            onTrySample: { [weak self] in
                guard let self, let window = self.onboardingWindow else { return }
                let panel = ChatPanelController.shared
                guard panel.viewModel.canStartGuideSample, !VoiceTypingController.shared.isActive else {
                    let alert = NSAlert()
                    alert.messageText = "请先完成当前任务或处理草稿"
                    alert.informativeText = "示例不会替换你的草稿。你可以稍后从「设置 → 通用」重新打开引导。"
                    alert.beginSheetModal(for: window)
                    return
                }
                window.close()
                panel.presentOnboardingSample()
            },
            onActions: { [weak self] in
                self?.onboardingWindow?.close()
                self?.openActionsSettings()
            }
        )
        let size = OnboardingCopy.windowSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "KoK 使用引导"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: guide.frame(width: size.width, height: size.height))
        window.center()
        onboardingWindow = window
        bringSettingsToFront(window)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === onboardingWindow else { return }
        onboardingWindow = nil
        UsageMetricsStore.shared.record(.onboardingCompleted)
        if settingsWindow == nil { NSApp.setActivationPolicy(.accessory) }
        UserDefaults.standard.set(true, forKey: "onboarding_shown")
    }
    
    @objc func openChat() {
        ChatPanelController.shared.openChat()
    }
    
    @objc func restoreScreenshotClipboard() {
        ChatPanelController.shared.restoreScreenshotClipboard()
    }
    
    @objc func checkForUpdates() {
        updaterController.checkForUpdates(nil)
    }

    // MARK: - Sparkle 温和提醒（后台 App 专用）

    /// 声明由我们自己做提醒：默认行为会在后台直接弹窗，用户很可能完全看不到。
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        // 后台自动检查到的新版本不弹窗，交给下面那个方法改成状态栏入口。
        false
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard !handleShowingUpdate else {
            // 用户主动检查：Sparkle 自己弹窗，我们的提示不再需要。
            pendingUpdateVersion = nil
            return
        }
        let version = update.displayVersionString
        pendingUpdateVersion = version
        StatusToast.shared.show(
            message: "KoK 有新版本 \(version)：点状态栏图标 → 安装更新",
            systemImage: "arrow.down.circle.fill",
            duration: 6
        )
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        pendingUpdateVersion = nil
    }

    @objc private func openActionMenu() {
        ActionPanelController.shared.invoke(id: nil)
    }

    @objc private func openActionsSettings() {
        SettingsRouter.shared.task = .actions
        showSettings(tab: nil)
    }

    @objc func openSettings() {
        showSettings(tab: nil)
    }

    @objc func openVoiceSettings() {
        SettingsRouter.shared.task = .voiceInput
        showSettings(tab: nil)
    }

    /// 打开设置窗口；指定页签时切到对应页（引导卡与面板错误条的「去设置」用）
    func showSettings(tab: SettingsTab?) {
        if let tab { SettingsRouter.shared.tab = tab }

        if let window = settingsWindow, window.isVisible {
            if window.isMiniaturized { window.deminiaturize(nil) }
            bringSettingsToFront(window)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: KOKSettingsWindow.defaultWidth,
                height: KOKSettingsWindow.defaultHeight
            ),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "KoK 设置"
        // 侧栏与内容区使用同一外观，标题栏不再画一条实色底。
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true
        window.contentMinSize = NSSize(
            width: KOKSettingsWindow.minWidth,
            height: KOKSettingsWindow.minHeight
        )
        window.center()
        window.contentView = NSHostingView(rootView: SettingsView())
        window.isReleasedWhenClosed = false
        settingsWindow = window

        // 关掉设置后把激活策略恢复成菜单栏形态（否则 Dock 图标会一直留着）
        if let observer = settingsCloseObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        settingsCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            if self?.onboardingWindow == nil { NSApp.setActivationPolicy(.accessory) }
            self?.settingsWindow = nil
            if let observer = self?.settingsCloseObserver {
                NotificationCenter.default.removeObserver(observer)
                self?.settingsCloseObserver = nil
            }
        }

        bringSettingsToFront(window)
    }

    /// 把设置窗口真正带到最前。
    ///
    /// KoK 是菜单栏 App（LSUIElement），没有 Dock 图标时 `NSApp.activate()` 不保证把窗口
    /// 压到当前前台 App 之上——表现就是「点了状态栏图标没反应」，窗口其实开在了别人后面。
    /// 所以设置打开期间临时切到 `.regular`（有 Dock 图标和主菜单），关闭后再恢复 `.accessory`。
    private func bringSettingsToFront(_ window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
    }
    
    // #12: 开机自启动
    @objc func toggleLaunchAtLogin() {
        if #available(macOS 13.0, *) {
            let service = SMAppService.mainApp
            do {
                if service.status == .enabled {
                    try service.unregister()
                } else {
                    try service.register()
                }
            } catch {
                print("开机自启动设置失败: \(error)")
            }
        }
    }
    
    func isLaunchAtLoginEnabled() -> Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }
    
    @objc func quitApp() {
        NSApp.terminate(nil)
    }
}
