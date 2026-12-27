//
//  HotKeyConflict.swift
//  KoK
//
//  探测一个组合现在能不能被 KoK 占用。
//
//  背景：soffes/HotKey 注册时把 `RegisterEventHotKey` 的返回值丢掉了，
//  所以「按了完全没反应」既可能是被别的 App 占了，也可能只是没注册上——
//  用户和客服都只能靠猜。这里用一次「注册 → 立刻注销」的试探把答案问出来，
//  试探本身不留任何注册，也不会触发任何动作。
//
//  这不是万能的：只装了 CGEventTap 之类监听、而不走 Carbon 热键的 App 抢不走组合，
//  探测会显示「可用」，但按下去仍然可能被它吃掉。这种情况只能靠用户在引导里真按一次。
//

import AppKit
import Carbon
import HotKey

enum HotKeyConflict {

    /// 试探用的签名：和 HotKey 自己的 "SSHk" 错开，避免两边的登记互相干扰
    private static let probeSignature: FourCharCode = {
        var result: FourCharCode = 0
        for char in "KOKp".utf16 { result = (result << 8) + FourCharCode(char) }
        return result
    }()

    /// 这个组合现在是否空闲。探测后立刻注销，不留任何注册。
    static func isAvailable(key: Key, modifiers: NSEvent.ModifierFlags) -> Bool {
        let normalized = modifiers.intersection(.deviceIndependentFlagsMask)
        // 只有修饰键、没有字母数字的组合没法注册成热键
        guard normalized.carbonFlags != 0 else { return false }

        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            key.carbonKeyCode,
            normalized.carbonFlags,
            EventHotKeyID(signature: probeSignature, id: 1),
            GetEventDispatcherTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else { return false }
        UnregisterEventHotKey(ref)
        return true
    }

    /// 系统级符号热键（Spotlight、输入法切换、截图等）里有没有同一个组合。
    ///
    /// 这些热键不一定和 `RegisterEventHotKey` 互相排斥，但按下去一定会被系统先吃掉，
    /// 所以单独查一次：注册得上也不代表真的能用。
    static func isTakenBySystemSymbolicHotKeys(key: Key, modifiers: NSEvent.ModifierFlags) -> Bool {
        let normalized = modifiers.intersection(.deviceIndependentFlagsMask)
        let targetCode = Int(key.carbonKeyCode)
        let targetModifiers = Int(normalized.carbonFlags)

        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr, let unmanaged else { return false }
        let entries = unmanaged.takeRetainedValue() as NSArray
        for case let entry as NSDictionary in entries {
            guard let code = (entry[kHISymbolicHotKeyCode as String] as? NSNumber)?.intValue,
                  let mods = (entry[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.intValue
            else { continue }
            let enabled = (entry[kHISymbolicHotKeyEnabled as String] as? NSNumber)?.boolValue ?? true
            guard enabled, code == targetCode, mods == targetModifiers else { continue }
            return true
        }
        return false
    }

    /// 综合判断：注册得上、且没有被系统符号热键占用。
    static func isUsable(key: Key, modifiers: NSEvent.ModifierFlags) -> Bool {
        isAvailable(key: key, modifiers: modifiers)
            && !isTakenBySystemSymbolicHotKeys(key: key, modifiers: modifiers)
    }
}
