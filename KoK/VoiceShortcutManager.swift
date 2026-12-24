//
//  VoiceShortcutManager.swift
//  KoK
//
//  「语音输入」的一等快捷键：默认是 Fn，也可以改成任意普通全局快捷键。
//  Carbon 不能单独注册 Fn，所以两条触发路径在这里汇合，对上层只有一套状态。
//

import AppKit
import Combine
import HotKey

enum VoiceInputShortcut: Equatable {
    case functionKey
    case hotKey(Key, NSEvent.ModifierFlags)
    case none

    var displayString: String {
        switch self {
        case .functionKey: return "Fn"
        case .hotKey(let key, let modifiers):
            return HotKeyManager.Shortcut(key: key, modifiers: modifiers).displayString
        case .none: return "未设置"
        }
    }

    var isEnabled: Bool {
        if case .none = self { return false }
        return true
    }
}

enum VoiceShortcutUpdateResult: Equatable {
    case applied(swappedWith: HotKeyAction?)
    /// 当前快捷键是 Fn（旧组合不能分配给另一个动作）时，只能拒绝，
    /// 否则就要把 Fn 也变成任意动作都能用的快捷键，超出这次修改范围。
    case conflict(HotKeyAction)
}

@MainActor
final class VoiceShortcutManager: ObservableObject {
    static let shared = VoiceShortcutManager()

    @Published private(set) var shortcut: VoiceInputShortcut
    /// 自检期间吞掉真实语音输入；由 VoiceShortcutRecorder 安装并清理。
    var testObserver: (() -> Void)?

    private static let keyCodeKey = "voice_input_shortcut_keycode"
    private static let modifiersKey = "voice_input_shortcut_modifiers"
    private static let legacyFnEnabledKey = "voice_typing_fn_enabled"

    private var hotKey: HotKey?
    private var started = false
    private var temporarilySuspended = false

    private init() {
        self.shortcut = Self.loadShortcut()
    }

    /// App 启动时调用。之前由 FunctionKeyMonitor 单独启动，现在统一从这里进入。
    func start() {
        started = true
        applyCurrentShortcut()
    }

    /// 设置页回到前台或截图浮层结束后调用：只补缺失的监听，不重复注册。
    func ensureRunning() {
        if !started {
            start()
            return
        }
        switch shortcut {
        case .functionKey:
            FunctionKeyMonitor.shared.ensureRunningIfEnabled()
        case .hotKey:
            if hotKey == nil { applyCurrentShortcut() }
        case .none:
            break
        }
    }

    var hotKeyShortcut: HotKeyManager.Shortcut? {
        guard case .hotKey(let key, let modifiers) = shortcut else { return nil }
        return HotKeyManager.Shortcut(key: key, modifiers: modifiers)
    }

    /// 试听或录制时暂时停掉当前语音触发，结束后按新状态恢复。
    func suspendTrigger() {
        temporarilySuspended = true
        hotKey = nil
        FunctionKeyMonitor.shared.setEnabled(false)
        HotKeyManager.shared.pause()
    }

    func resumeTrigger() {
        temporarilySuspended = false
        HotKeyManager.shared.resume()
        applyCurrentShortcut()
    }

    @discardableResult
    func update(_ newShortcut: VoiceInputShortcut) -> VoiceShortcutUpdateResult {
        if newShortcut == shortcut {
            applyCurrentShortcut()
            return .applied(swappedWith: nil)
        }

        switch newShortcut {
        case .functionKey, .none:
            persist(newShortcut)
            shortcut = newShortcut
            applyCurrentShortcut()
            return .applied(swappedWith: nil)

        case .hotKey(let key, let modifiers):
            let normalized = modifiers.intersection(.deviceIndependentFlagsMask)
            let candidate = HotKeyManager.Shortcut(key: key, modifiers: normalized)

            if let other = HotKeyManager.shared.shortcuts.first(where: {
                $0.value.isSame(as: candidate)
            })?.key {
                if case .hotKey(let oldKey, let oldModifiers) = shortcut {
                    // 双方都有普通组合：直接交换，用户不需要再手工改另一个动作。
                    HotKeyManager.shared.register(other, key: oldKey, modifiers: oldModifiers)
                } else {
                    return .conflict(other)
                }
                persist(.hotKey(key, normalized))
                shortcut = .hotKey(key, normalized)
                applyCurrentShortcut()
                return .applied(swappedWith: other)
            }

            persist(.hotKey(key, normalized))
            shortcut = .hotKey(key, normalized)
            applyCurrentShortcut()
            return .applied(swappedWith: nil)
        }
    }

    /// 从「普通动作」的快捷键录制器换过来的快捷键。
    func adoptHotKey(key: Key, modifiers: NSEvent.ModifierFlags) {
        let normalized = modifiers.intersection(.deviceIndependentFlagsMask)
        persist(.hotKey(key, normalized))
        shortcut = .hotKey(key, normalized)
        applyCurrentShortcut()
    }

    func handleKeyDown() {
        if let testObserver {
            testObserver()
            return
        }
        VoiceTypingController.shared.voiceShortcutDown()
    }

    func handleKeyUp() {
        if testObserver != nil { return }
        VoiceTypingController.shared.voiceShortcutUp()
    }

    // MARK: - 应用快捷键

    private func applyCurrentShortcut() {
        hotKey = nil
        guard started, !temporarilySuspended else { return }

        switch shortcut {
        case .functionKey:
            FunctionKeyMonitor.shared.setEnabled(true)
        case .hotKey(let key, let modifiers):
            FunctionKeyMonitor.shared.setEnabled(false)
            let hotKey = HotKey(key: key, modifiers: modifiers)
            hotKey.keyDownHandler = { [weak self] in
                self?.handleKeyDown()
            }
            hotKey.keyUpHandler = { [weak self] in
                self?.handleKeyUp()
            }
            self.hotKey = hotKey
        case .none:
            FunctionKeyMonitor.shared.setEnabled(false)
        }
    }

    // MARK: - 持久化

    static func loadShortcut(from defaults: UserDefaults = .standard) -> VoiceInputShortcut {
        let keyCode = defaults.integer(forKey: keyCodeKey)
        let modifierRaw = defaults.integer(forKey: modifiersKey)
        if (keyCode != 0 || modifierRaw != 0),
           let key = Key(carbonKeyCode: UInt32(keyCode)) {
            return .hotKey(key, NSEvent.ModifierFlags(rawValue: UInt(modifierRaw)))
        }
        let enabled = defaults.object(forKey: legacyFnEnabledKey) as? Bool ?? true
        return enabled ? .functionKey : .none
    }

    private func persist(_ newShortcut: VoiceInputShortcut) {
        let defaults = UserDefaults.standard
        switch newShortcut {
        case .functionKey:
            defaults.removeObject(forKey: Self.keyCodeKey)
            defaults.removeObject(forKey: Self.modifiersKey)
            defaults.set(true, forKey: Self.legacyFnEnabledKey)
        case .none:
            defaults.removeObject(forKey: Self.keyCodeKey)
            defaults.removeObject(forKey: Self.modifiersKey)
            defaults.set(false, forKey: Self.legacyFnEnabledKey)
        case .hotKey(let key, let modifiers):
            defaults.set(Int(key.carbonKeyCode), forKey: Self.keyCodeKey)
            defaults.set(modifiers.rawValue, forKey: Self.modifiersKey)
            // 旧的 Fn 监听只看这个 bool；写 false 保证迁移后不会两套触发。
            defaults.set(false, forKey: Self.legacyFnEnabledKey)
        }
    }
}
