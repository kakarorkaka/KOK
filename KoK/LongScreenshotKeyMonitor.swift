//
//  LongScreenshotKeyMonitor.swift
//  KoK
//
//  长截图期间临时装的全局回车 / Esc：底层 App 仍然拿焦点，
//  所以不能只靠本地 keyDown 监听；这里用 event tap 并吞掉这两个键。
//

import AppKit
import CoreGraphics
import Foundation

@MainActor
final class LongScreenshotKeyMonitor {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var onFinish: (() -> Void)?
    private var onCancel: (() -> Void)?

    func start(
        onFinish: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        stop()
        self.onFinish = onFinish
        self.onCancel = onCancel

        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: longScreenshotKeyTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            Diagnostics.log("long screenshot: keyboard event tap unavailable")
            return
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            Diagnostics.log("long screenshot: cannot create keyboard run loop source")
            return
        }

        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        onFinish = nil
        onCancel = nil
    }

    /// 返回 true 表示这个事件应该被吞掉。
    fileprivate func handle(type: CGEventType, keyCode: Int64) -> Bool {
        switch keyCode {
        case 36, 76: // Return / 小键盘 Enter
            if type == .keyDown {
                onFinish?()
            }
            return true
        case 53: // Esc
            if type == .keyDown {
                onCancel?()
            }
            return true
        default:
            return false
        }
    }

    fileprivate func reenable() {
        guard let eventTap else { return }
        CGEvent.tapEnable(tap: eventTap, enable: true)
        Diagnostics.log("long screenshot: keyboard event tap reenabled")
    }
}

private nonisolated func longScreenshotKeyTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else {
        return Unmanaged.passUnretained(event)
    }

    let monitor = Unmanaged<LongScreenshotKeyMonitor>
        .fromOpaque(userInfo)
        .takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        Task { @MainActor in
            monitor.reenable()
        }
        return Unmanaged.passUnretained(event)
    }

    guard type == .keyDown || type == .keyUp else {
        return Unmanaged.passUnretained(event)
    }

    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
    guard keyCode == 36 || keyCode == 76 || keyCode == 53 else {
        return Unmanaged.passUnretained(event)
    }

    if type == .keyDown {
        let keyType = type
        Task { @MainActor in
            _ = monitor.handle(type: keyType, keyCode: keyCode)
        }
    }
    return nil
}
