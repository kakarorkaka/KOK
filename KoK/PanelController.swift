//
//  PanelController.swift
//  KoK
//
//  悬浮面板控制器基类：面板创建、鼠标附近定位、点击外部与 Esc 关闭。
//  翻译面板（WindowManager）与对话面板（ChatPanelController）共用这套逻辑。
//

import AppKit
import SwiftUI

@MainActor
class PanelController: NSObject, NSWindowDelegate {
    
    var panel: NSPanel?
    
    private var clickMonitor: Any?
    private var keyMonitor: Any?
    
    var isVisible: Bool { panel?.isVisible ?? false }
    
    // MARK: - 子类可覆盖的尺寸
    
    var preferredWidth: CGFloat { 400 }
    var preferredHeight: CGFloat { 100 }
    var minimumSize: NSSize { NSSize(width: 300, height: 100) }
    var maximumSize: NSSize { NSSize(width: 800, height: 800) }
    
    /// 持久化用键名，子类覆盖避免互相覆盖
    var persistenceKey: String { "panel" }
    
    /// 是否记住用户拖出来的大小（翻译面板宽度固定，只有对话面板需要）
    var wantsSizePersistence: Bool { false }
    
    /// Esc 键行为，默认直接隐藏
    var onEscape: (() -> Void)?
    
    /// 面板内的其它快捷键（⌘↩ / ⌘C / ⌘R 等）。返回 true 表示已消费。
    var onKeyDown: ((NSEvent) -> Bool)?
    
    /// 即将显示时调用，用于与其它面板互斥
    var onWillShow: (() -> Void)?
    
    // MARK: - 构建
    
    func makePanel() {
        var initialSize = NSSize(width: preferredWidth, height: preferredHeight)
        if wantsSizePersistence, let saved = Self.restoredSize(for: persistenceKey) {
            initialSize = saved
        }
        
        let panel = FloatingPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.minSize = minimumSize
        panel.maxSize = maximumSize
        panel.delegate = self
        panel.onUserResizeEnd = { [weak self] in self?.userDidResizePanel() }
        
        self.panel = panel
    }
    
    // MARK: - 大小记忆
    
    func userDidResizePanel() {
        saveSize()
    }

    func saveSize() {
        guard wantsSizePersistence, let panel else { return }
        let size = panel.frame.size
        UserDefaults.standard.set(
            "\(Int(size.width.rounded())),\(Int(size.height.rounded()))",
            forKey: "panel_size_\(persistenceKey)"
        )
    }
    
    static func restoredSize(for key: String) -> NSSize? {
        guard let raw = UserDefaults.standard.string(forKey: "panel_size_\(key)") else { return nil }
        let parts = raw.split(separator: ",").compactMap { Int($0) }
        guard parts.count == 2, parts[0] > 100, parts[1] > 100 else { return nil }
        return NSSize(width: parts[0], height: parts[1])
    }
    
    func installContent<V: View>(_ view: V) {
        // The controller owns the window frame. Long text must wrap or scroll,
        // never promote its intrinsic size to an NSWindow minimum.
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        panel?.contentView = host
    }
    
    // MARK: - 显示 / 隐藏
    
    /// 显示在鼠标附近，并自动避免超出屏幕。
    /// - Parameter activate: 是否把 App 提到前台。语音场景要传 false——
    ///   一旦抢走焦点，模拟 ⌘C 就抓不到原来那个 App 里选中的内容了。
    func showWindow(activate: Bool = true, makeKey: Bool = true) {
        guard let panel = panel else { return }
        onWillShow?()
        
        let mouseLoc = NSEvent.mouseLocation
        // 用「鼠标所在的那块屏幕」，而不是 NSScreen.main。
        // NSScreen.main 是「有 key window 的那块屏」，多显示器下常常不是鼠标这块：
        // 拿错屏幕的 visibleFrame 做边界修正，面板会被推到另一块屏幕上，
        // 用户看着自己这块屏只会觉得「按了没反应」。
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLoc) })
                ?? NSScreen.main
        else { return }
        let screenFrame = screen.visibleFrame
        let panelWidth = panel.frame.width
        let panelHeight = max(panel.frame.height, minimumSize.height)
        
        var x = mouseLoc.x + 10
        var y = mouseLoc.y - panelHeight
        
        // 右侧超出 → 弹到左边
        if x + panelWidth > screenFrame.maxX { x = mouseLoc.x - panelWidth - 10 }
        // 左侧超出 → 贴左边
        if x < screenFrame.minX { x = screenFrame.minX + 5 }
        // 底部超出 → 弹到上方
        if y < screenFrame.minY { y = mouseLoc.y + 10 }
        // 顶部超出
        if y + panelHeight > screenFrame.maxY { y = screenFrame.maxY - panelHeight }
        
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        if makeKey {
            panel.makeKeyAndOrderFront(nil)
        } else {
            // 只显示、不成为 key window：让原 App 继续持有键盘焦点，
            // 否则接下来模拟的 ⌘C 会打到我们自己身上，抓不到它的选中内容
            panel.orderFrontRegardless()
        }
        if activate {
            NSApp.activate()
        }
        Diagnostics.log("panel: 显示  activate=\(activate)  makeKey=\(makeKey)")
        
        startMonitors()
    }
    
    func hideWindow() {
        panel?.orderOut(nil)
        stopMonitors()
        Diagnostics.log("panel: 隐藏（\(persistenceKey)）")
    }
    
    func toggle() {
        isVisible ? hideWindow() : showWindow()
    }
    
    /// 按内容形态调整高度：保持上沿位置不变，并夹在屏幕可见区域内。
    /// 翻译卡片用紧凑高度，提问再展开，面板不会一直挂着一大块空白。
    func setPanelHeight(_ height: CGFloat, animated: Bool = false) {
        guard let panel else { return }
        
        let clamped = min(max(height, minimumSize.height), maximumSize.height)
        guard abs(panel.frame.height - clamped) > 0.5 else { return }
        
        var frame = panel.frame
        let top = frame.maxY
        frame.size.height = clamped
        frame.origin.y = top - clamped
        
        let center = NSPoint(x: frame.midX, y: frame.midY)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main {
            let visible = screen.visibleFrame
            if frame.minY < visible.minY { frame.origin.y = visible.minY }
            if frame.maxY > visible.maxY { frame.origin.y = visible.maxY - clamped }
            if frame.maxX > visible.maxX { frame.origin.x = visible.maxX - frame.width }
            if frame.minX < visible.minX { frame.origin.x = visible.minX }
        }
        
        if animated, panel.isVisible {
            KOKWindowMotion.setFrame(of: panel, to: frame)
        } else {
            panel.setFrame(frame, display: true)
        }
    }
    
    // MARK: - 事件监听
    
    /// 截图等临时覆盖界面结束后，也可在原位置重新接管键盘和外部点击。
    func startMonitors() {
        stopMonitors()
        
        // 点击面板外部关闭
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hideWindow()
        }
        
        // Esc 关闭；其余快捷键交给子类（翻译卡片的 ⌘↩ / ⌘C / ⌘R）
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isKeyWindow,
                  (event.window ?? NSApp.keyWindow) === panel, !ScreenshotCapture.isActive else { return event }
            // 选字期间 Esc / 回车 / 组合键归输入法，不能关闭面板或覆盖原文。
            if let editor = self.panel?.firstResponder as? NSTextView, editor.hasMarkedText() {
                return event
            }
            
            if event.keyCode == 53 {
                if let onEscape = self.onEscape {
                    onEscape()
                } else {
                    self.hideWindow()
                }
                return nil
            }
            
            if let onKeyDown, onKeyDown(event) {
                return nil
            }
            
            return event
        }
    }
    
    func stopMonitors() {
        if let monitor = clickMonitor {
            NSEvent.removeMonitor(monitor)
            clickMonitor = nil
        }
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}
