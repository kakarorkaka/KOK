//
//  HotKeyManager.swift
//  KoK
//
//  Created by Kakar on 2025/12/4.
//

import SwiftUI
import HotKey
import Carbon
import Combine

// MARK: - 系统侧抽象

/// 一个已注册的全局热键。
///
/// 抽成协议是为了让「注册 / 暂停 / 恢复」这套逻辑能在单元测试里跑：
/// 测试进程不能真的去抢系统的 ⌘2 / ⌘3 / ⌥C（用户正在运行的 KoK 已经占着它们）。
protocol HotKeyHandle: AnyObject {
    var keyDownHandler: (() -> Void)? { get set }
    var keyUpHandler: (() -> Void)? { get set }
    /// true = 已从系统注销；false = 在册
    var isPaused: Bool { get set }
}

extension HotKey: HotKeyHandle {}

/// 创建全局热键的系统侧。
protocol HotKeySystem: AnyObject {
    func makeHotKey(key: Key, modifiers: NSEvent.ModifierFlags) -> HotKeyHandle
    /// 这个组合现在是否空闲（探测后不留任何注册）。
    /// 默认实现一律返回 true：测试里的假系统不需要真的去探测系统。
    func isCombinationUsable(key: Key, modifiers: NSEvent.ModifierFlags) -> Bool
}

extension HotKeySystem {
    func isCombinationUsable(key: Key, modifiers: NSEvent.ModifierFlags) -> Bool { true }
}

/// 生产实现：包一层 soffes/HotKey（Carbon RegisterEventHotKey）。
final class LiveHotKeySystem: HotKeySystem {
    func makeHotKey(key: Key, modifiers: NSEvent.ModifierFlags) -> HotKeyHandle {
        HotKey(key: key, modifiers: modifiers)
    }

    func isCombinationUsable(key: Key, modifiers: NSEvent.ModifierFlags) -> Bool {
        HotKeyConflict.isUsable(key: key, modifiers: modifiers)
    }
}

// MARK: - 快捷键动作

/// 一个动作对应一个全局快捷键。新增功能只需在这里加一个 case。
enum HotKeyAction: String, CaseIterable, Identifiable {
    case translate
    /// 合并键：点按打开提问面板，按住开始录音
    case chat
    /// 框选屏幕区域作为上下文
    case screenshot
    /// 朗读当前选中的单词 / 文字（系统 TTS）
    case speak
    
    var id: String { rawValue }
    
    var title: String {
        switch self {
        case .translate: return "翻译"
        case .chat: return "提问"
        case .screenshot: return "截图"
        case .speak: return "朗读"
        }
    }
    
    /// 说明文字，用在设置页的注释里
    var hint: String? {
        switch self {
        case .translate: return nil
        case .chat: return "划词、复制截图或指向图片，点按打字，按住说话"
        case .screenshot: return "框选屏幕区域，标注后可复制或保存"
        case .speak: return "朗读选中的文字，再按一次停止"
        }
    }
    
    // 语音键由 VoiceShortcutManager 单独管理。其余全局快捷键只在用户选配后注册。
    static let primary: [Self] = [.translate, .chat]

    var defaultShortcut: (key: Key, modifiers: NSEvent.ModifierFlags)? {
        switch self {
        case .translate: return (.two, [.command])
        case .chat: return (.three, [.command])
        case .screenshot, .speak: return nil
        }
    }

    var isOptional: Bool { defaultShortcut == nil }

    /// 默认键被占用时依次尝试的替代组合，按「最不容易撞车」排序。
    ///
    /// 刻意避开两类组合：⌥ 单键（iShot 等截图工具常占）与 ⌘+数字（浏览器 / Xcode 切标签页）。
    var alternativeShortcuts: [(key: Key, modifiers: NSEvent.ModifierFlags)] {
        switch self {
        case .translate:
            return [(.one, [.control]), (.two, [.control]), (.one, [.command, .shift]), (.two, [.command, .option])]
        case .chat:
            return [(.three, [.control]), (.four, [.control]), (.three, [.command, .shift]), (.three, [.command, .option])]
        case .screenshot:
            return [(.c, [.command, .shift]), (.c, [.control]), (.x, [.control, .option])]
        case .speak:
            return [(.l, [.control]), (.l, [.command, .shift]), (.s, [.control])]
        }
    }
}

// MARK: - 快捷键管理

/// 管理多个全局快捷键。
///
/// 与 1.x 的差异：过去只支持单个快捷键（`onTrigger`），现在按 `HotKeyAction` 注册多个。
/// 旧的 `shortcut_keycode` / `shortcut_modifiers` 会被自动迁移到 `.translate`，用户设置不丢。
class HotKeyManager: ObservableObject {
    static let shared = HotKeyManager()
    
    /// 每个动作的按下回调
    var handlers: [HotKeyAction: () -> Void] = [:]
    
    /// 每个动作的松开回调（只有「按住说话」需要）
    var releaseHandlers: [HotKeyAction: () -> Void] = [:]
    
    @Published private(set) var shortcuts: [HotKeyAction: Shortcut] = [:]

    /// 眼下被别的 App（或系统热键）占着、KoK 抢不到的动作。
    /// 表现就是「按了完全没反应」——注册动作本身不会报错，所以必须单独探测。
    @Published private(set) var conflictedActions: Set<HotKeyAction> = []
    
    @Published private(set) var disabledActions: Set<HotKeyAction> = []
    var questionKeyLabel: String? {
        guard !disabledActions.contains(.chat), !conflictedActions.contains(.chat) else { return nil }
        return shortcut(for: .chat)?.displayString
    }

    /// 未启用的键只保留设置，不占用语音、动作菜单或自定义动作的组合。
    var activeShortcuts: [HotKeyAction: Shortcut] {
        shortcuts.filter { !disabledActions.contains($0.key) }
    }

    static let disabledKey = "kok.disabledBuiltinShortcuts"
    private var suspended = false

    func setEnabled(_ enabled: Bool, for action: HotKeyAction) {
        guard enabled == disabledActions.contains(action) else { return }
        if enabled {
            guard let key = shortcuts[action], Self.rejectionMessage(for: key) == nil else {
                conflictedActions.insert(action)
                return
            }
            guard !activeShortcuts.values.contains(where: { $0.isSame(as: key) }),
                  actionShortcutOwner?(key) == nil,
                  VoiceShortcutManager.shared.hotKeyShortcut?.isSame(as: key) != true,
                  system.isCombinationUsable(key: key.key, modifiers: key.modifiers)
            else {
                conflictedActions.insert(action)
                return
            }
            disabledActions.remove(action)
            register(action, key: key.key, modifiers: key.modifiers)
            if suspended { hotKeys.values.forEach { $0.isPaused = true } }
        } else {
            disabledActions.insert(action)
            if let handle = hotKeys.removeValue(forKey: action) {
                handle.keyDownHandler = nil
                handle.keyUpHandler = nil
                handle.isPaused = true
            }
            conflictedActions.remove(action)
        }
        saveDisabledActions()
    }

    private func saveDisabledActions() {
        defaults.set(disabledActions.map(\.rawValue).sorted(), forKey: Self.disabledKey)
    }

    private let defaults: UserDefaults
    private let system: HotKeySystem
    private var hotKeys: [HotKeyAction: HotKeyHandle] = [:]
    
    /// 正在录制哪个动作的快捷键（nil = 没在录）
    @Published private(set) var recordingAction: HotKeyAction?
    
    /// 录制多久没有输入就自动放弃（别让三个全局快捷键一直处于注销状态）
    static let recordingAutoAbandonSeconds: TimeInterval = 15
    
    private var autoAbandonTask: Task<Void, Never>?
    
    /// 这次录制结束时的回调（超时放弃 / 被别的录制器顶掉 / 正常收尾都会触发）
    private var onRecordingEnd: (() -> Void)?
    
    /// 是不是正在录制
    var isRecording: Bool { recordingAction != nil }
    var actionShortcutOwner: ((Shortcut) -> String?)?
    var actionPauseChanged: ((Bool) -> Void)?
    
    struct Shortcut {
        let key: Key
        let modifiers: NSEvent.ModifierFlags

        var isReservedForWindow: Bool {
            (key == .q || key == .w) && modifiers.intersection([.command, .option, .control, .shift]) == .command
        }
        
        /// 只比较用户可感知的部分（忽略设备相关标志位）
        func isSame(as other: Shortcut) -> Bool {
            key.carbonKeyCode == other.key.carbonKeyCode
                && normalized(modifiers) == normalized(other.modifiers)
        }
        
        private func normalized(_ flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
            flags.intersection(.deviceIndependentFlagsMask)
        }
        
        /// 给人看的写法，如 ⌘1、⌥C。设置页与首次引导共用。
        var displayString: String {
            var result = ""
            let flags = normalized(modifiers)
            if flags.contains(.control) { result += "⌃" }
            if flags.contains(.option) { result += "⌥" }
            if flags.contains(.shift) { result += "⇧" }
            if flags.contains(.command) { result += "⌘" }
            result += Self.keyName(for: key)
            return result
        }
        
        static func keyName(for key: Key) -> String {
            let mapping: [Key: String] = [
                .a: "A", .b: "B", .c: "C", .d: "D", .e: "E", .f: "F",
                .g: "G", .h: "H", .i: "I", .j: "J", .k: "K", .l: "L",
                .m: "M", .n: "N", .o: "O", .p: "P", .q: "Q", .r: "R",
                .s: "S", .t: "T", .u: "U", .v: "V", .w: "W", .x: "X",
                .y: "Y", .z: "Z",
                .zero: "0", .one: "1", .two: "2", .three: "3", .four: "4",
                .five: "5", .six: "6", .seven: "7", .eight: "8", .nine: "9",
                .space: "Space", .return: "Return", .tab: "Tab", .escape: "Esc",
                .delete: "Delete", .forwardDelete: "Fwd Del",
                .upArrow: "↑", .downArrow: "↓", .leftArrow: "←", .rightArrow: "→",
                .f1: "F1", .f2: "F2", .f3: "F3", .f4: "F4", .f5: "F5",
                .f6: "F6", .f7: "F7", .f8: "F8", .f9: "F9", .f10: "F10",
                .f11: "F11", .f12: "F12",
            ]
            return mapping[key] ?? String(describing: key).uppercased()
        }
    }

    private static let shortcutModifiers: NSEvent.ModifierFlags = [
        .command, .option, .control, .shift,
    ]

    /// 所有普通快捷键共用的限制，与动作无关。语音输入的 Fn 走独立通路，不经过这里的 Key。
    static func rejectionMessage(for shortcut: Shortcut) -> String? {
        let normalized = Shortcut(
            key: shortcut.key,
            modifiers: shortcut.modifiers.intersection(shortcutModifiers)
        )
        if normalized.key == .escape {
            return "Esc 用于取消，请换一个组合"
        }
        if normalized.modifiers.isEmpty {
            return "快捷键至少需要 ⌘、⌥、⌃ 或 ⇧ 中的一个修饰键"
        }
        if normalized.isReservedForWindow {
            return "⌘W、⌘Q 用于关闭和退出，请换一个组合"
        }
        return nil
    }

    static func rejectionMessage(for key: Key, modifiers: NSEvent.ModifierFlags) -> String? {
        rejectionMessage(for: Shortcut(
            key: key,
            modifiers: modifiers.intersection(shortcutModifiers)
        ))
    }

    /// 仅用于已保存的非法组合提示；合法但与系统/其它应用冲突时返回 nil。
    func unavailableShortcutMessage(for action: HotKeyAction) -> String? {
        guard let shortcut = shortcuts[action] else { return nil }
        return Self.rejectionMessage(for: shortcut)
    }
    
    init(system: HotKeySystem = LiveHotKeySystem(), defaults: UserDefaults = .standard) {
        self.system = system
        self.defaults = defaults
        disabledActions = Set((defaults.stringArray(forKey: Self.disabledKey) ?? [])
            .compactMap(HotKeyAction.init(rawValue:)))
        HotKeyAction.allCases.forEach { loadShortcut(for: $0) }
        // 语音输入现在只走 Fn；清掉旧版自己保存的 ⌥V 配置，避免残留死数据。
        defaults.removeObject(forKey: "shortcut_voiceTyping_keycode")
        defaults.removeObject(forKey: "shortcut_voiceTyping_modifiers")
        // 完成迁移后再落版本号，保证迁移只发生一次
        defaults.set(Self.defaultsVersion, forKey: Self.defaultsVersionKey)
    }
    
    // MARK: - 默认值迁移
    
    /// 内置默认值版本。每次更换默认键就 +1。
    private static let defaultsVersionKey = "shortcut_defaults_version"
    private static let defaultsVersion = 2
    
    /// 历史上作为默认值发布过、现已废弃的组合。
    /// 用户保存的值命中这里，说明他从没手动改过，就跟着新默认一起升级。
    private static let deprecatedDefaults: [HotKeyAction: [(Key, NSEvent.ModifierFlags)]] = [
        .translate: [(.d, [.option])],
        .chat: [(.a, [.option]), (.k, [.option]), (.one, [.command])],
    ]
    
    private static func isDeprecatedDefault(_ action: HotKeyAction, key: Key, modifierRaw: Int) -> Bool {
        guard let candidates = deprecatedDefaults[action] else { return false }
        return candidates.contains { candidate in
            candidate.0.carbonKeyCode == key.carbonKeyCode
                && Int(candidate.1.rawValue) == modifierRaw
        }
    }
    
    // MARK: - 注册
    
    /// 注册（或替换）某个动作的快捷键。旧实例释放时会自动注销。
    func register(_ action: HotKeyAction, key: Key, modifiers: NSEvent.ModifierFlags) {
        let modifiers = modifiers.intersection(Self.shortcutModifiers)
        let shortcut = Shortcut(key: key, modifiers: modifiers)
        // 非法组合不能替换正在生效的旧快捷键，更不能注册进系统。
        guard Self.rejectionMessage(for: shortcut) == nil else { return }

        // 先注销再探测，避免重录同一组合时把自己当成冲突；废弃句柄不能再触发动作。
        if let old = hotKeys.removeValue(forKey: action) {
            old.keyDownHandler = nil
            old.keyUpHandler = nil
            old.isPaused = true
        }

        if disabledActions.contains(action) {
            shortcuts[action] = shortcut
            save(action, key: key, modifiers: modifiers)
            conflictedActions.remove(action)
            return
        }

        // 先探一次：注册动作本身不会告诉我们「这个组合已经被别人占了」。
        let usable = system.isCombinationUsable(key: key, modifiers: modifiers)
        
        let hotKey = system.makeHotKey(key: key, modifiers: modifiers)
        
        hotKey.keyDownHandler = { [weak self, weak hotKey] in
            guard let self, let hotKey, self.hotKeys[action] === hotKey, !hotKey.isPaused else { return }
            self.handlers[action]?()
        }
        
        // 「按住说话」靠它判断松手
        hotKey.keyUpHandler = { [weak self, weak hotKey] in
            guard let self, let hotKey, self.hotKeys[action] === hotKey, !hotKey.isPaused else { return }
            self.releaseHandlers[action]?()
        }
        
        hotKeys[action] = hotKey
        shortcuts[action] = Shortcut(key: key, modifiers: modifiers)
        save(action, key: key, modifiers: modifiers)
        if usable {
            conflictedActions.remove(action)
        } else {
            conflictedActions.insert(action)
        }
        
        // 录制期间 pause() 把所有动作都注销了，这里只重建了当前动作。
        // 其余动作必须一起恢复，否则改完一个键，另外两个就再也不响应了。
        resumeOthers(than: action)
    }
    
    /// 把除某个动作之外、仍处于注销状态的热键重新注册回系统。
    private func resumeOthers(than action: HotKeyAction) {
        for (other, handle) in hotKeys where other != action {
            guard handle.isPaused else { continue }
            handle.isPaused = false
        }
    }
    
    /// 开始录制：先结束掉别的录制器，暂停所有热键，并在超时后自动放弃。
    /// - Parameters:
    ///   - seconds: 多久没有输入就自动放弃
    ///   - onEnd: 这次录制结束时的回调（超时放弃、被别的录制器顶掉、正常收尾都会触发），
    ///            视图据此退出录制态
    func beginRecording(
        _ action: HotKeyAction,
        autoAbandonAfter seconds: TimeInterval = recordingAutoAbandonSeconds,
        onEnd: (() -> Void)? = nil
    ) {
        // 同一时刻只允许一个录制器：先把上一个结束掉，并通知它的视图退出录制态。
        // 不这么做的话，两个监视器都装着，按一个组合会被注册两次。
        if let current = recordingAction, current != action {
            endRecording(current)
        }
        
        recordingAction = action
        onRecordingEnd = onEnd
        // 录制任何快捷键时，语音输入自己的监听也不能抢键。
        VoiceShortcutManager.shared.suspendTrigger()
        pause()
        
        autoAbandonTask?.cancel()
        autoAbandonTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            guard let self, self.endRecording(action) else { return }
        }
    }
    
    /// 结束录制（提交 / Esc / 取消按钮 / 超时 / 视图消失都走这里）：恢复所有热键。
    /// 传入 action 时，只有正在录制的确实是它才会结束——别的录制器接管后不要误伤。
    /// 没在录制时什么都不做，返回 false。
    @discardableResult
    func endRecording(_ action: HotKeyAction? = nil) -> Bool {
        guard let current = recordingAction else { return false }
        if let action, action != current { return false }
        
        autoAbandonTask?.cancel()
        autoAbandonTask = nil
        recordingAction = nil
        
        let callback = onRecordingEnd
        onRecordingEnd = nil
        resume()
        VoiceShortcutManager.shared.resumeTrigger()
        callback?()
        return true
    }
    
    func shortcut(for action: HotKeyAction) -> Shortcut? {
        shortcuts[action]
    }

    /// 这个动作被占用时，给一个现在就能用的替代组合；一个都没有就返回 nil。
    ///
    /// 每次调用都会真的去探测系统，所以只在界面上需要显示时才调，不要放进视图的每次求值里。
    func suggestedAlternative(for action: HotKeyAction) -> Shortcut? {
        for candidate in action.alternativeShortcuts {
            let shortcut = Shortcut(key: candidate.key, modifiers: candidate.modifiers)
            guard actionShortcutOwner?(shortcut) == nil else { continue }
            // 不能和 KoK 自己的其它动作撞
            guard !activeShortcuts.contains(where: { $0.key != action && $0.value.isSame(as: shortcut) }) else {
                continue
            }
            guard system.isCombinationUsable(key: candidate.key, modifiers: candidate.modifiers) else {
                continue
            }
            return shortcut
        }
        return nil
    }

    /// 一键换掉被占用的组合。
    @discardableResult
    func applySuggestedAlternative(for action: HotKeyAction) -> Bool {
        guard let alternative = suggestedAlternative(for: action) else { return false }
        return assignShortcut(action, key: alternative.key, modifiers: alternative.modifiers) == .applied
    }

    enum ShortcutAssignment: Equatable {
        case applied
        case swapped(HotKeyAction)
        case swappedWithVoiceInput
        case rejected(String)
    }

    /// 用户显式录制一个快捷键时调用：和 KoK 内其它动作撞键就直接交换，
    /// 不让两个动作共享一个组合，也不把冲突留给用户。
    @discardableResult
    func assignShortcut(
        _ action: HotKeyAction,
        key: Key,
        modifiers: NSEvent.ModifierFlags
    ) -> ShortcutAssignment {
        let normalized = modifiers.intersection(Self.shortcutModifiers)
        let candidate = Shortcut(key: key, modifiers: normalized)
        if let message = Self.rejectionMessage(for: candidate) {
            return .rejected(message)
        }
        if let owner = actionShortcutOwner?(candidate) { return .rejected("该组合已用于「\(owner)」") }

        if let voice = VoiceShortcutManager.shared.hotKeyShortcut,
           voice.isSame(as: candidate) {
            if action.isOptional || disabledActions.contains(action) { return .rejected("该组合已用于语音输入") }
            guard let previous = exchangeSource(for: action) else {
                return .rejected("当前快捷键不可用，请先重新录制后再交换")
            }
            register(action, key: key, modifiers: normalized)
            VoiceShortcutManager.shared.adoptHotKey(key: previous.key, modifiers: previous.modifiers)
            return .swappedWithVoiceInput
        }

        if let other = activeShortcuts.first(where: { $0.key != action && $0.value.isSame(as: candidate) })?.key {
            if action.isOptional || other.isOptional || disabledActions.contains(action) {
                return .rejected("该组合已用于「\(other.title)」，请换一个组合")
            }
            guard let previous = exchangeSource(for: action) else {
                return .rejected("当前快捷键不可用，请先重新录制后再交换")
            }
            register(other, key: previous.key, modifiers: previous.modifiers)
            register(action, key: key, modifiers: normalized)
            return .swapped(other)
        }

        if action.isOptional {
            // 保留仍能工作的旧键，不把已被其它应用占用的组合存为新绑定。
            let unchanged = activeShortcuts[action]?.isSame(as: candidate) == true
            guard unchanged || system.isCombinationUsable(key: key, modifiers: normalized) else {
                return .rejected("该组合已被占用，请换一个组合")
            }
            if disabledActions.remove(action) != nil { saveDisabledActions() }
        }
        register(action, key: key, modifiers: normalized)
        return .applied
    }

    /// 交换时不能把当前已失效的快捷键转交给另一个动作。
    private func exchangeSource(for action: HotKeyAction) -> Shortcut? {
        guard let previous = shortcuts[action],
              Self.rejectionMessage(for: previous) == nil else { return nil }
        return previous
    }

    /// 录制快捷键时暂停所有监听，避免误触发
    func pause(keepingChat: Bool = false) {
        suspended = true
        actionPauseChanged?(true)
        for (action, handle) in hotKeys where !(keepingChat && action == .chat) {
            handle.isPaused = true
        }
    }
    
    func resume() {
        suspended = false
        hotKeys.values.forEach { $0.isPaused = false }
        actionPauseChanged?(false)
    }
    
    // MARK: - 持久化
    
    private func keyCodeKey(_ action: HotKeyAction) -> String {
        "shortcut_\(action.rawValue)_keycode"
    }
    
    private func modifiersKey(_ action: HotKeyAction) -> String {
        "shortcut_\(action.rawValue)_modifiers"
    }
    
    private func save(_ action: HotKeyAction, key: Key, modifiers: NSEvent.ModifierFlags) {
        defaults.set(Int(key.carbonKeyCode), forKey: keyCodeKey(action))
        defaults.set(modifiers.rawValue, forKey: modifiersKey(action))
    }
    
    private func loadShortcut(for action: HotKeyAction) {
        // Carbon 的 A 键码就是 0。必须区分「从未保存」和「保存了裸 A」。
        var stored = defaults.object(forKey: keyCodeKey(action)) != nil
        var keyCode = defaults.integer(forKey: keyCodeKey(action))
        var modifierRaw = defaults.integer(forKey: modifiersKey(action))
        
        // 迁移 1.x 的单快捷键配置，保证老用户已设置的 ⌥D 不丢失
        if action == .translate, !stored, modifierRaw == 0 {
            stored = defaults.object(forKey: "shortcut_keycode") != nil
            keyCode = defaults.integer(forKey: "shortcut_keycode")
            modifierRaw = defaults.integer(forKey: "shortcut_modifiers")
        }
        
        // 内置默认值变更：仅当保存的组合恰好是「历史默认值」时才跟随升级，
        // 用户自己改过的组合不动。
        let storedVersion = defaults.integer(forKey: Self.defaultsVersionKey)
        if storedVersion < Self.defaultsVersion, let code = UInt32(exactly: keyCode),
           let key = Key(carbonKeyCode: code),
           Self.isDeprecatedDefault(action, key: key, modifierRaw: modifierRaw),
           let fallback = action.defaultShortcut {
            register(action, key: fallback.key, modifiers: fallback.modifiers)
            return
        }
        
        if stored, let code = UInt32(exactly: keyCode), let key = Key(carbonKeyCode: code) {
            let modifiers = NSEvent.ModifierFlags(rawValue: UInt(exactly: modifierRaw) ?? 0)
                .intersection(Self.shortcutModifiers)
            let shortcut = Shortcut(key: key, modifiers: modifiers)
            if Self.rejectionMessage(for: shortcut) != nil {
                // 旧版可能存过非法组合：只展示并标记不可用，不改写旧持久化值，也不自动重绑。
                shortcuts[action] = shortcut
                conflictedActions.insert(action)
                return
            }
            register(action, key: key, modifiers: modifiers)
            return
        }
        
        // 旧版本会写入已注册的默认组合。只要有有效存档就沿用，缺失时不再自动占键。
        guard let fallback = action.defaultShortcut else {
            disabledActions.insert(action)
            return
        }
        register(action, key: fallback.key, modifiers: fallback.modifiers)
    }
}
