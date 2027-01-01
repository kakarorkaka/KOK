//
//  FunctionKeyMonitor.swift
//  KoK
//
//  只传递独立 Fn 的边沿和组合取消信号，不拦截系统快捷键。

import AppKit
import Carbon.HIToolbox
import Foundation

@MainActor
final class FunctionKeyMonitor {
    static let shared = FunctionKeyMonitor()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var sleepObserver: NSObjectProtocol?
    private var generation = 0

    private(set) var physicalFnDown = false
    private(set) var fnKeyDownCount: UInt32 = 0
    private var isEnabled = false

    private init() {}

    /// App 启动时调用：根据设置决定是否开始监听。
    func startIfEnabled() {
        setEnabled(VoiceShortcutManager.shared.shortcut == .functionKey)
    }

    /// 设置页切换时调用。
    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled {
            start()
        } else {
            stop()
        }
    }

    /// 用户可能在 App 启动后才去授辅助功能权限；回到 App 时再试一次，
    /// 不要逼用户重启 KoK 才能用 Fn。
    func ensureRunningIfEnabled() {
        let enabled = VoiceShortcutManager.shared.shortcut == .functionKey
        guard enabled else { return }
        if !isEnabled {
            isEnabled = true
        }
        // 初次启动时即使没有 AX 权限，NSEvent 降级监听也可能已存在。
        // 授权后只补装 tap，不销毁旧监听，也不打断正在进行的听写。
        if eventTap == nil && (globalMonitor == nil && localMonitor == nil || Permissions.accessibilityTrusted) {
            start()
        }
    }

    // MARK: - 监听生命周期

    private func start() {
        guard eventTap == nil, !physicalFnDown else { return }
        isEnabled = true
        installNSEventMonitors()
        if sleepObserver == nil {
            sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.resetPress(stopping: true) }
            }
        }
        guard Permissions.accessibilityTrusted else { return }

        let eventMask =
            CGEventMask(1 << CGEventType.flagsChanged.rawValue)
            | CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.keyUp.rawValue)

        guard let tap = Self.makeEventTap(location: .cghidEventTap, eventMask: eventMask, owner: self)
            ?? Self.makeEventTap(location: .cgSessionEventTap, eventMask: eventMask, owner: self)
            ?? Self.makeEventTap(location: .cgAnnotatedSessionEventTap, eventMask: eventMask, owner: self) else {
            Diagnostics.log("fn: event tap unavailable; NSEvent fallback only trusted=\(Permissions.accessibilityTrusted)")
            return
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            Diagnostics.log("fn: cannot create run loop source; NSEvent fallback only")
            return
        }

        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        Diagnostics.log("fn: event tap active trusted=\(Permissions.accessibilityTrusted)")
    }

    private func resetPress(stopping: Bool) {
        generation &+= 1
        physicalFnDown = false
        VoiceShortcutManager.shared.interruptFunction(whileStopping: stopping)
    }

    private func stop() {
        resetPress(stopping: true)
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        sleepObserver = nil

        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil

        removeNSEventMonitors()
        Diagnostics.log("fn: stopped")
    }

    private static func makeEventTap(
        location: CGEventTapLocation,
        eventMask: CGEventMask,
        owner: FunctionKeyMonitor
    ) -> CFMachPort? {
        CGEvent.tapCreate(
            tap: location,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: functionKeyEventTapCallback,
            userInfo: Unmanaged.passUnretained(owner).toOpaque()
        )
    }

    // MARK: - NSEvent 降级路径

    private func installNSEventMonitors() {
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
                self?.fallback(event)
            }
        }

        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
                self?.fallback(event)
                return event
            }
        }
    }

    private func removeNSEventMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        globalMonitor = nil
        localMonitor = nil
    }

    private func fallback(_ event: NSEvent) {
        guard eventTap == nil, let raw = event.cgEvent else { return }
        handle(raw)
    }

    // 取图时 KoK 自己发出的 ⌘C 不应取消正在进行的指令。
    nonisolated static let copyMarker: Int64 = 0x4b6f4b436f7079

    nonisolated enum Edge: Equatable { case down, up, chord, ignore }
    nonisolated static func edge(type: CGEventType, flags: CGEventFlags, keyCode: Int64) -> Edge {
        let modifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
        guard keyCode == Int64(kVK_Function) else {
            // 方向键、F 键也携带 secondaryFn，不能据此推断 Fn 被按下。
            if type == .keyDown || (type == .flagsChanged && !flags.intersection(modifiers).isEmpty) {
                return .chord
            }
            return .ignore
        }
        if type == .keyUp || (type == .flagsChanged && !flags.contains(.maskSecondaryFn)) { return .up }
        return flags.intersection(modifiers).isEmpty ? .down : .chord
    }

    fileprivate func handle(_ event: CGEvent) {
        guard isEnabled, event.getIntegerValueField(.eventSourceUserData) != Self.copyMarker else { return }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if event.type == .keyDown, code == Int64(kVK_Function) { fnKeyDownCount &+= 1 }
        let edge = Self.edge(type: event.type, flags: event.flags, keyCode: code)
        switch edge {
        case .down:
            guard !physicalFnDown else { return }
            physicalFnDown = true
        case .up:
            guard physicalFnDown else { return }
            physicalFnDown = false
        case .chord:
            // 先按 ⌘ 再按 Fn 也算组合。直到 Fn 松开都不能启动独立入口。
            if code == Int64(kVK_Function) { physicalFnDown = true }
            guard physicalFnDown else { return }
        case .ignore:
            return
        }
        // 系统 tap 只识别边沿。按顺序异步分发，不在回调中创建窗口、取材或启动录音。
        let token = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isEnabled, token == self.generation else { return }
            switch edge {
            case .down: VoiceShortcutManager.shared.functionDown()
            case .up: VoiceShortcutManager.shared.functionUp()
            case .chord: VoiceShortcutManager.shared.interruptFunction()
            case .ignore: break
            }
        }
    }

    fileprivate func reenableEventTap() {
        resetPress(stopping: false)
        guard let eventTap, isEnabled else { return }
        CGEvent.tapEnable(tap: eventTap, enable: true)
        Diagnostics.log("fn: event tap reenabled")
    }
}

// MARK: - CGEventTapCallback

/// C 回调只在主 RunLoop 上调用。先识别物理按键，再交给主队列处理。
private nonisolated func functionKeyEventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else {
        return Unmanaged.passUnretained(event)
    }

    let monitor = Unmanaged<FunctionKeyMonitor>
        .fromOpaque(userInfo)
        .takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { monitor.reenableEventTap() }
        return Unmanaged.passUnretained(event)
    }

    guard type == .flagsChanged || type == .keyDown || type == .keyUp else {
        return Unmanaged.passUnretained(event)
    }

    // 此 tap 的 RunLoopSource 只安装到主 RunLoop。保持事件顺序，不将外部按键排队或存储。
    MainActor.assumeIsolated { monitor.handle(event) }

    // 不吞事件：Fn 仍可照常和别的键组合使用。
    return Unmanaged.passUnretained(event)
}
