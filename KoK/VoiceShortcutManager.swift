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
    case rejected(String)
    /// 当前快捷键是 Fn（旧组合不能分配给另一个动作）时，只能拒绝，
    /// 否则就要把 Fn 也变成任意动作都能用的快捷键，超出这次修改范围。
    case conflict(HotKeyAction)
}

@MainActor
final class VoiceShortcutManager: ObservableObject {
    static let shared = VoiceShortcutManager()

    @Published private(set) var shortcut: VoiceInputShortcut
    /// 当前语音快捷键本身不可用时的原因；与「被其它动作占用」分开提示。
    @Published private(set) var shortcutIssue: String?

    private static let keyCodeKey = "voice_input_shortcut_keycode"
    private static let modifiersKey = "voice_input_shortcut_modifiers"
    private static let legacyFnEnabledKey = "voice_typing_fn_enabled"
    /// 停用前最后一个可用快捷键：重新启用时直接恢复，不用用户再录一遍。
    private static let lastKeyCodeKey = "voice_input_last_keycode"
    private static let lastModifiersKey = "voice_input_last_modifiers"
    private static let lastWasFnKey = "voice_input_last_was_fn"

    private var hotKey: HotKey?
    private var started = false
    private var temporarilySuspended = false

    private init() {
        let shortcut = Self.loadShortcut()
        self.shortcut = shortcut
        self.shortcutIssue = Self.validationMessage(for: shortcut)
    }

    /// App 启动时调用。之前由 FunctionKeyMonitor 单独启动，现在统一从这里进入。
    func start() {
        started = true
        applyCurrentShortcut()
    }

    /// 设置页回到前台或截图浮层结束后调用：只补缺失的监听，不重复注册。
    func ensureRunning() {
        guard !temporarilySuspended else { return }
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
        return HotKeyManager.Shortcut(
            key: key,
            modifiers: modifiers.intersection([.command, .option, .control, .shift])
        )
    }

    /// Fn 是独立通路，不做普通组合键的限制；.none 表示停用，也不是非法值。
    static func validationMessage(for shortcut: VoiceInputShortcut) -> String? {
        guard case .hotKey(let key, let modifiers) = shortcut else { return nil }
        return HotKeyManager.rejectionMessage(for: key, modifiers: modifiers)
    }

    /// 试听或录制时暂时停掉当前语音触发，结束后按新状态恢复。
    func suspendTrigger(keepingChat: Bool = false) {
        if hotKey != nil { VoiceTypingController.shared.functionKeyMonitorStopped() }
        temporarilySuspended = true
        hotKey = nil
        interruptFunction(whileStopping: true)
        screenshotCommands = keepingChat && smartFn
        FunctionKeyMonitor.shared.setEnabled(screenshotCommands)
        HotKeyManager.shared.pause(keepingChat: keepingChat)
    }

    func resumeTrigger() {
        screenshotCommands = false
        temporarilySuspended = false
        HotKeyManager.shared.resume()
        applyCurrentShortcut()
    }

    @discardableResult
    func update(_ newShortcut: VoiceInputShortcut) -> VoiceShortcutUpdateResult {
        if let issue = Self.validationMessage(for: newShortcut) {
            return .rejected(issue)
        }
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
            let normalized = modifiers.intersection([.command, .option, .control, .shift])
            let candidate = HotKeyManager.Shortcut(key: key, modifiers: normalized)
            if let owner = HotKeyManager.shared.actionShortcutOwner?(candidate) {
                return .rejected("该组合已用于「\(owner)」")
            }

            if let other = HotKeyManager.shared.activeShortcuts.first(where: {
                $0.value.isSame(as: candidate)
            })?.key {
                if other.isOptional { return .conflict(other) }
                guard let previous = hotKeyShortcut,
                      Self.validationMessage(for: shortcut) == nil else {
                    return .conflict(other)
                }
                // 双方都有可用普通组合：直接交换，用户不需要再手工改另一个动作。
                HotKeyManager.shared.register(other, key: previous.key, modifiers: previous.modifiers)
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

    /// 启用 / 停用语音输入。停用时记住原来的键，重新启用直接恢复（没有记录就回到 Fn）。
    /// 「停用」不再放在快捷键行里——那一行只负责录键，和其它四个动作保持一致。
    @discardableResult
    func setEnabled(_ enabled: Bool) -> VoiceShortcutUpdateResult {
        if enabled {
            guard !shortcut.isEnabled else { return .applied(swappedWith: nil) }
            return update(Self.loadLastEnabled() ?? .functionKey)
        }
        guard shortcut.isEnabled else { return .applied(swappedWith: nil) }
        Self.persistLastEnabled(shortcut)
        return update(.none)
    }

    /// 从「普通动作」的快捷键录制器换过来的快捷键。
    func adoptHotKey(key: Key, modifiers: NSEvent.ModifierFlags) {
        let normalized = modifiers.intersection([.command, .option, .control, .shift])
        // 调用方交换前已校验；这里再兜底，非法组合不能落入语音快捷键。
        guard Self.validationMessage(for: .hotKey(key, normalized)) == nil else { return }
        persist(.hotKey(key, normalized))
        shortcut = .hotKey(key, normalized)
        applyCurrentShortcut()
    }

    private let functionPress = FnPress()
    private var legacyFnDown = false
    private var screenshotCommands = false

    var smartFn: Bool {
        shortcut == .functionKey && VoiceTypingController.FnMode.resolve(
            VoiceTypingController.storedModeRawValue, for: shortcut) == .smart
    }

    func functionDown() {
        guard started, shortcut == .functionKey, !temporarilySuspended || screenshotCommands else { return }
        guard smartFn else {
            guard !temporarilySuspended else { return }
            legacyFnDown = true
            handleKeyDown()
            return
        }
        let typing = VoiceTypingController.shared
        guard typing.prepareForFnPress() else { return }
        if typing.isActive {
            // 连按或按住第二次均只结束本轮听写。组合键不结束听写。
            functionPress.begin(tap: { typing.finishFnDictation() },
                                hold: nil, finish: { _ in })
            return
        }
        let chat = ChatPanelController.shared
        guard !chat.hasPendingChatPress, !chat.viewModel.isListening, !chat.viewModel.isTranscribing,
              !ActionPanelController.shared.recordingSpeech, !LongScreenshotController.shared.isActive,
              let origin = FnOrigin() else { return }
        functionPress.begin(tap: { [weak self] in
            guard self?.smartFn == true, !origin.screenshot, origin.valid, !typing.isActive else { return }
            typing.voiceShortcutDown()
        }, hold: { [weak self] in
            guard self?.smartFn == true, FunctionKeyMonitor.shared.physicalFnDown, origin.valid else { return false }
            return chat.beginFnCommand(at: origin.mouse)
        }, finish: { cancelled in
            chat.endFnCommand(cancelled: cancelled)
        })
    }

    func functionUp() {
        if legacyFnDown {
            legacyFnDown = false
            handleKeyUp()
        } else {
            functionPress.end()
        }
    }

    func interruptFunction(whileStopping: Bool = false) {
        if functionPress.active { functionPress.end(cancelled: true) }
        if legacyFnDown || whileStopping {
            legacyFnDown = false
            VoiceTypingController.shared.functionKeyMonitorStopped()
        }
    }

    func handleKeyDown() {
        VoiceTypingController.shared.voiceShortcutDown()
    }

    func handleKeyUp() {
        VoiceTypingController.shared.voiceShortcutUp()
    }

    // MARK: - 应用快捷键

    private func applyCurrentShortcut() {
        let issue = Self.validationMessage(for: shortcut)
        shortcutIssue = issue
        if hotKey != nil { VoiceTypingController.shared.functionKeyMonitorStopped() }
        hotKey = nil
        guard started, !temporarilySuspended else { return }

        switch shortcut {
        case .functionKey:
            FunctionKeyMonitor.shared.setEnabled(true)
        case .hotKey(let key, let modifiers):
            FunctionKeyMonitor.shared.setEnabled(false)
            guard issue == nil else { return }
            let hotKey = HotKey(
                key: key,
                modifiers: modifiers.intersection([.command, .option, .control, .shift])
            )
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
        // 旧版语音设置用 (0, 0) 表示没有自定义组合，仍以 Fn 开关为准。
        if (keyCode != 0 || modifierRaw != 0), defaults.object(forKey: keyCodeKey) != nil {
            guard let code = UInt32(exactly: keyCode), let key = Key(carbonKeyCode: code) else { return .none }
            return .hotKey(key, NSEvent.ModifierFlags(rawValue: UInt(exactly: modifierRaw) ?? 0))
        }
        let enabled = defaults.object(forKey: legacyFnEnabledKey) as? Bool ?? true
        return enabled ? .functionKey : .none
    }

    private static func persistLastEnabled(_ value: VoiceInputShortcut) {
        let defaults = UserDefaults.standard
        switch value {
        case .functionKey:
            defaults.removeObject(forKey: lastKeyCodeKey)
            defaults.removeObject(forKey: lastModifiersKey)
            defaults.set(true, forKey: lastWasFnKey)
        case .hotKey(let key, let modifiers):
            defaults.set(Int(key.carbonKeyCode), forKey: lastKeyCodeKey)
            defaults.set(modifiers.rawValue, forKey: lastModifiersKey)
            defaults.set(false, forKey: lastWasFnKey)
        case .none:
            break
        }
    }

    private static func loadLastEnabled() -> VoiceInputShortcut? {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: lastWasFnKey) != nil else { return nil }  // 从没停用过
        if defaults.bool(forKey: lastWasFnKey) { return .functionKey }
        let keyCode = defaults.integer(forKey: lastKeyCodeKey)
        let modifierRaw = defaults.integer(forKey: lastModifiersKey)
        guard let code = UInt32(exactly: keyCode), let key = Key(carbonKeyCode: code) else { return .functionKey }
        return .hotKey(key, NSEvent.ModifierFlags(rawValue: UInt(exactly: modifierRaw) ?? 0))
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
