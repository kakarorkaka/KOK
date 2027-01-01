import AppKit
import Combine
import HotKey
import SwiftUI

/// 存物理键位，不把键盘布局生成的字符当作身份。Fn 仍专用于听写。
struct ActionShortcut: Codable, Hashable {
    let code: UInt32
    let flags: UInt
    private static let mask: NSEvent.ModifierFlags = [.command, .option, .shift, .control]

    init(key: Key, modifiers: NSEvent.ModifierFlags) {
        code = key.carbonKeyCode
        flags = modifiers.intersection(Self.mask).rawValue
    }

    var shortcut: HotKeyManager.Shortcut? {
        guard let key = Key(carbonKeyCode: code) else { return nil }
        return .init(key: key, modifiers: NSEvent.ModifierFlags(rawValue: flags))
    }
    var displayString: String { shortcut?.displayString ?? "无效快捷键" }
    var validationError: String? {
        guard let shortcut, flags & ~Self.mask.rawValue == 0 else { return "无法识别这个组合，请重新录制" }
        if let issue = HotKeyManager.rejectionMessage(for: shortcut) { return issue }
        if shortcut.modifiers == .shift { return "请搭配 ⌘、⌥ 或 ⌃，避免影响正常输入" }
        if shortcut.modifiers == .command, [Key.c, .v, .x, .a, .z, .s, .f, .tab, .space, .return, .comma].contains(shortcut.key) {
            return "这是常用的系统操作，请换一个组合"
        }
        return nil
    }
}

struct ActionProblem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
final class ActionHotKeys: ObservableObject {
    static let shared = ActionHotKeys(store: .shared, system: LiveHotKeySystem(), voiceStore: .shared) {
        var result = HotKeyManager.shared.activeShortcuts.map { ($0.value, $0.key.title) }
        if let voice = VoiceShortcutManager.shared.hotKeyShortcut { result.append((voice, "语音输入")) }
        return result
    }
    @Published private(set) var issues: [UUID: String] = [:]
    @Published private(set) var paletteIssue: String?
    private let voiceStore: VoiceActionStore?
    private var held: VoiceActionBinding?
    // 普通 AI 动作和动作菜单可区分点按与长按。本机工具和专用语音动作沿用各自的行为。
    private struct ContextPress {
        let token = UUID()
        let action: KoKAction?
        let shortcut: ActionShortcut
        let owner: NSRunningApplication?
        var listening = false
    }
    private var contextPress: ContextPress?
    private var thresholdTask: Task<Void, Never>?
    var holdThreshold: Duration = .milliseconds(320)
    var beginContextHold: ((UUID?) -> Void)?
    var endContextHold: ((_ cancelled: Bool) -> Void)?

    private func valid(_ press: ContextPress) -> Bool {
        if let action = press.action { return store.actions.contains(action) }
        return store.paletteShortcut == press.shortcut
    }

    private func contextDown(id: UUID?, key: ActionShortcut) {
        guard contextPress == nil, held == nil else { return }
        let action = store.actions.first { $0.id == id }
        guard beginContextHold != nil, action?.isLocal != true, action?.guidance != .screenshot else {
            handler?(id)
            return
        }
        let press = ContextPress(action: action, shortcut: key, owner: NSWorkspace.shared.frontmostApplication)
        contextPress = press
        thresholdTask = Task { [weak self, holdThreshold] in
            do { try await Task.sleep(for: holdThreshold) } catch { return }
            guard let self, self.contextPress?.token == press.token else { return }
            guard !self.paused, self.valid(press), NSWorkspace.shared.frontmostApplication == press.owner else {
                self.cancelContextPress()
                return
            }
            self.contextPress?.listening = true
            self.beginContextHold?(id)
        }
    }

    private func contextUp(key: ActionShortcut) {
        guard let press = contextPress, press.shortcut == key else { return }
        thresholdTask?.cancel()
        thresholdTask = nil
        contextPress = nil
        if press.listening {
            endContextHold?(!valid(press))
        } else if valid(press), NSWorkspace.shared.frontmostApplication == press.owner {
            handler?(press.action?.id)
        }
    }

    private func cancelContextPress() {
        thresholdTask?.cancel()
        thresholdTask = nil
        let cancel = contextPress?.listening == true
        contextPress = nil
        if cancel { endContextHold?(true) }
    }

    var voiceDown: ((VoiceActionBinding) -> Void)?
    var voiceUp: ((UUID) -> Void)?
    var voiceCancel: ((UUID?) -> Void)?
    private let system: HotKeySystem
    private let store: ActionStore
    private var registrations: [UUID?: (ActionShortcut, HotKeyHandle)] = [:]
    private var subscriptions = Set<AnyCancellable>()
    private var paused = false
    private var handler: ((UUID?) -> Void)?
    private let existing: () -> [(HotKeyManager.Shortcut, String)]

    init(store: ActionStore, system: HotKeySystem, voiceStore: VoiceActionStore? = nil,
         existing: @escaping () -> [(HotKeyManager.Shortcut, String)]) {
        self.store = store
        self.voiceStore = voiceStore
        self.system = system
        self.existing = existing
    }

    func start(_ handler: @escaping (UUID?) -> Void) {
        self.handler = handler
        subscriptions.removeAll()
        store.$actions.combineLatest(store.$paletteShortcut).dropFirst().sink { [weak self] _ in
            // @Published 在赋值前通知；合并同一轮编辑后再读完整快照。
            Task { @MainActor [weak self] in self?.refresh() }
        }.store(in: &subscriptions)
        voiceStore?.$items.dropFirst().sink { [weak self] items in
            guard let self else { return }
            if let held = self.held, !items.contains(held) { self.held = nil }
            // 在修改生效前取消旧定义，含已经松手、仍在等待翻译的会话。
            for previous in self.voiceStore?.items ?? [] where !items.contains(previous) {
                self.voiceCancel?(previous.id)
            }
            Task { @MainActor [weak self] in self?.refresh() }
        }.store(in: &subscriptions)
        refresh()
    }

    func setPaused(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        if value {
            cancelContextPress()
            held = nil
            voiceCancel?(nil)
        } else { refresh() }
        for (_, handle) in registrations.values where handle.isPaused != value { handle.isPaused = value }
    }

    func owner(of shortcut: HotKeyManager.Shortcut) -> String? {
        if store.paletteShortcut?.shortcut?.isSame(as: shortcut) == true { return "动作菜单" }
        if let owner = voiceStore?.items.first(where: { $0.enabled && $0.shortcut?.shortcut?.isSame(as: shortcut) == true }) { return owner.name }
        return store.actions.first { $0.isEnabled && $0.shortcut?.shortcut?.isSame(as: shortcut) == true }?.name
    }

    func check(_ shortcut: ActionShortcut?, excluding id: UUID?) throws {
        guard let shortcut else { return }
        if let message = shortcut.validationError { throw ActionProblem(message) }
        guard let combo = shortcut.shortcut else { throw ActionProblem("请重新录制快捷键") }
        if let owner = existing().first(where: { $0.0.isSame(as: combo) }) {
            throw ActionProblem("\(shortcut.displayString) 已用于「\(owner.1)」。请先修改原快捷键。")
        }
        if id != nil && store.paletteShortcut == shortcut { throw ActionProblem("这个组合已用于动作菜单") }
        if let other = store.actions.first(where: { $0.id != id && $0.isEnabled && $0.shortcut == shortcut }) {
            throw ActionProblem("这个组合已用于「\(other.name)」")
        }
        if let other = voiceStore?.items.first(where: { $0.id != id && $0.enabled && $0.shortcut == shortcut }) {
            throw ActionProblem("这个组合已用于「\(other.name)」")
        }
        if registrations[id]?.0 != shortcut || registrations[id]?.1.isPaused == true {
            guard system.isCombinationUsable(key: combo.key, modifiers: combo.modifiers) else {
                throw ActionProblem("这个组合不可用。请换一个，或清除快捷键后从菜单运行。")
            }
        }
    }

    func refresh() {
        guard handler != nil else { return }
        guard !paused else { return }
        if let press = contextPress, !valid(press) { cancelContextPress() }
        var desired: [UUID?: ActionShortcut] = [:]
        desired[nil] = store.paletteShortcut
        for action in store.actions where action.isEnabled { desired[action.id] = action.shortcut }
        for voice in voiceStore?.items ?? [] where voice.enabled { desired[voice.id] = voice.shortcut }
        for (id, binding) in registrations where desired[id] != binding.0 {
            binding.1.keyDownHandler = nil
            binding.1.keyUpHandler = nil
            binding.1.isPaused = true
            registrations[id] = nil
        }
        var errors: [UUID: String] = [:]
        var menuError: String?
        for (id, key) in desired {
            do {
                try check(key, excluding: id)
                guard registrations[id] == nil, let combo = key.shortcut else { continue }
                let handle = system.makeHotKey(key: combo.key, modifiers: combo.modifiers)
                handle.keyDownHandler = { [weak self, weak handle] in
                    guard let self, let handle, !self.paused, !handle.isPaused,
                          self.registrations[id]?.1 === handle else { return }
                    if let id {
                        if let action = self.voiceStore?.items.first(where: { $0.id == id && $0.enabled && $0.shortcut == key }) {
                            guard self.held == nil, self.contextPress == nil else { return }
                            self.held = action
                            self.voiceDown?(action)
                            return
                        }
                        guard self.store.actions.contains(where: { $0.isEnabled && $0.id == id && $0.shortcut == key }) else { return }
                    } else if self.store.paletteShortcut != key { return }
                    self.contextDown(id: id, key: key)
                }
                handle.keyUpHandler = { [weak self, weak handle] in
                    guard let self, let handle, !self.paused, !handle.isPaused,
                          self.registrations[id]?.1 === handle else { return }
                    self.contextUp(key: key)
                    guard let id, self.held?.id == id else { return }
                    self.held = nil
                    self.voiceUp?(id)
                }
                registrations[id] = (key, handle)
            } catch {
                if contextPress?.shortcut == key { cancelContextPress() }
                if let (_, old) = registrations.removeValue(forKey: id) {
                    old.keyDownHandler = nil
                    old.keyUpHandler = nil
                    old.isPaused = true
                    if let id, voiceStore?.items.contains(where: { $0.id == id }) == true {
                        if held?.id == id { held = nil }
                        voiceCancel?(id)
                    }
                }
                if let id { errors[id] = error.localizedDescription } else { menuError = error.localizedDescription }
            }
        }
        issues = errors
        paletteIssue = menuError
    }
}

struct ActionShortcutPicker: View {
    @Binding var shortcut: ActionShortcut?
    @State private var recording = false
    @State private var issue: String?
    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    guard !recording, let window = NSApp.keyWindow else { return }
                    issue = nil
                    ShortcutRecordingSession.shared.start(window: window, action: nil, onEnd: { recording = false }) { captured in
                        guard case .hotKey(let key, let flags) = captured else {
                            issue = "Fn 保留给语音输入，请使用组合键"
                            return
                        }
                        let candidate = ActionShortcut(key: key, modifiers: flags)
                        issue = candidate.validationError
                        if issue == nil { shortcut = candidate }
                    }
                    recording = true
                } label: {
                    if shortcut != nil || recording {
                        KOKShortcutRecorderLabel(shortcut: shortcut?.displayString ?? "", isRecording: recording, recordingTitle: "请按组合键…")
                    } else {
                        Text("录制快捷键").font(KOKType.control)
                    }
                }
                .buttonStyle(KOKShortcutRecorderButtonStyle(isRecording: recording))
                .accessibilityLabel(recording ? "请按组合键，Esc 取消" : "录制快捷键，当前\(shortcut?.displayString ?? "未设置")")
                if shortcut != nil && !recording {
                    Button { shortcut = nil; issue = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(KOKColor.inkMuted).help("清除快捷键").accessibilityLabel("清除快捷键")
                }
            }
            if let issue { Text(issue).font(KOKType.caption).foregroundStyle(KOKColor.danger) }
        }
        .onDisappear { if recording { ShortcutRecordingSession.shared.cancel() } }
    }
}
