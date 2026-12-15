//
//  FunctionKeyMonitor.swift
//  KoK
//
//  Fn 键的全局监听：按住 Fn 说话，松开收尾。
//
//  普通全局快捷键（Carbon RegisterEventHotKey）不能注册单独的 Fn 键，
//  所以这里用一个 CGEvent tap 看 flagsChanged / Fn keyDown / keyUp。
//  仍然装着 NSEvent 的全局 + 本地 flagsChanged 监听作为降级路径。
//
//  注意：这个监听只负责「按下/松开」，录音的启停、录音失败兜底
//  都仍然由 VoiceTypingController 管理；两个入口通过 Trigger 互斥。
//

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

    private var physicalFnDown = false
    private var triggeredByFn = false
    private var isEnabled = false

    private init() {}

    /// App 启动时调用：根据设置决定是否开始监听。
    func startIfEnabled() {
        let enabled = UserDefaults.standard.object(forKey: "voice_typing_fn_enabled") as? Bool ?? true
        setEnabled(enabled)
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
        let enabled = UserDefaults.standard.object(forKey: "voice_typing_fn_enabled") as? Bool ?? true
        guard enabled else { return }
        if !isEnabled {
            isEnabled = true
        }
        if eventTap == nil && globalMonitor == nil && localMonitor == nil {
            start()
        }
    }

    // MARK: - 监听生命周期

    private func start() {
        guard eventTap == nil, globalMonitor == nil, localMonitor == nil else { return }
        physicalFnDown = false
        triggeredByFn = false
        isEnabled = true
        installNSEventMonitors()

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

    private func stop() {
        if triggeredByFn {
            triggeredByFn = false
            VoiceTypingController.shared.keyUp(.functionKey)
        }
        physicalFnDown = false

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
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
                let flags = event.modifierFlags
                Task { @MainActor in
                    self?.handleNSEventFlags(flags)
                }
            }
        }

        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
                let flags = event.modifierFlags
                Task { @MainActor in
                    self?.handleNSEventFlags(flags)
                }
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

    private func handleNSEventFlags(_ flags: NSEvent.ModifierFlags) {
        let other = !flags.intersection([.shift, .control, .option, .command, .capsLock]).isEmpty
        update(isFnDown: flags.contains(.function), otherModifiersDown: other, source: "nsevent")
    }

    // MARK: - 事件处理

    fileprivate func handleCGEvent(
        type: CGEventType,
        flags: CGEventFlags,
        keyCode: Int64,
        source: String
    ) {
        let otherFlags: CGEventFlags = [
            .maskAlphaShift,
            .maskShift,
            .maskControl,
            .maskAlternate,
            .maskCommand,
            .maskHelp
        ]
        let otherModifiersDown = !flags.intersection(otherFlags).isEmpty

        switch type {
        case .flagsChanged:
            update(
                isFnDown: flags.contains(.maskSecondaryFn),
                otherModifiersDown: otherModifiersDown,
                source: source
            )
        case .keyDown:
            guard keyCode == Int64(kVK_Function) else { return }
            update(isFnDown: true, otherModifiersDown: otherModifiersDown, source: source)
        case .keyUp:
            guard keyCode == Int64(kVK_Function) else { return }
            update(isFnDown: false, otherModifiersDown: otherModifiersDown, source: source)
        default:
            break
        }
    }

    private func update(isFnDown: Bool, otherModifiersDown: Bool, source: String) {
        if isFnDown {
            guard !physicalFnDown else { return }
            physicalFnDown = true
            guard !otherModifiersDown else {
                Diagnostics.log("fn: Fn pressed with other modifiers; ignored (\(source))")
                return
            }
            triggeredByFn = true
            Diagnostics.log("fn: down (\(source))")
            VoiceTypingController.shared.keyDown(.functionKey)
        } else {
            guard physicalFnDown else { return }
            physicalFnDown = false
            guard triggeredByFn else { return }
            triggeredByFn = false
            Diagnostics.log("fn: up (\(source))")
            VoiceTypingController.shared.keyUp(.functionKey)
        }
    }

    fileprivate func reenableEventTap() {
        guard let eventTap else { return }
        CGEvent.tapEnable(tap: eventTap, enable: true)
        Diagnostics.log("fn: event tap reenabled")
    }
}

// MARK: - CGEventTapCallback

/// 注意：这里必须是非隔离的 C 回调；不能直接触碰 @MainActor 的 monitor，
/// 只把事件数据丢回主线程处理。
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
        Task { @MainActor in
            monitor.reenableEventTap()
        }
        return Unmanaged.passUnretained(event)
    }

    guard type == .flagsChanged || type == .keyDown || type == .keyUp else {
        return Unmanaged.passUnretained(event)
    }

    let flags = event.flags
    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

    if type == .keyDown || type == .keyUp, keyCode != Int64(kVK_Function) {
        return Unmanaged.passUnretained(event)
    }

    Task { @MainActor in
        monitor.handleCGEvent(
            type: type,
            flags: flags,
            keyCode: keyCode,
            source: "tap"
        )
    }

    // 不吞事件：Fn 仍可照常和别的键组合使用。
    return Unmanaged.passUnretained(event)
}
