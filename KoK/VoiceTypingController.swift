//
//  VoiceTypingController.swift
//  KoK
//
//  说话落字：和「语音提问」共用同一套系统识别，但结果不打开面板，
//  而是把整理后的文字直接插回当前光标。
//
//  第一版的范围刻意很小：
//  - 按住热键说话，松开转写；
//  - 可选地用当前对话引擎做一次轻量整理；
//  - 通过剪贴板 + ⌘V 插入目标 App，插入失败就把文字放回 KoK 输入框。
//

import AppKit
import Foundation
import SwiftUI

@MainActor
final class VoiceTypingController {
    static let shared = VoiceTypingController()

    /// 谁按下了这次说话：全局快捷键还是 Fn。
    /// 两个入口同时按到时，只让启动它的那个入口负责松手收尾。
    enum Trigger {
        case shortcut
        case functionKey

        var name: String {
            switch self {
            case .shortcut: return "shortcut"
            case .functionKey: return "fn"
            }
        }
    }

    private enum InsertResult {
        case inserted
        case noTarget
        case needsAccessibility
    }

    let model: VoiceTypingHUDModel
    let voice: VoiceInputService

    private let hud: VoiceTypingHUDController
    private let llm = LLMClient()
    private let engineManager = EngineManager.shared

    private var startTask: Task<Void, Never>?
    private var finalizeTask: Task<Void, Never>?
    private var resetTask: Task<Void, Never>?
    private var maxDurationTask: Task<Void, Never>?
    private var isPressed = false
    private var activeTrigger: Trigger?
    private var targetApp: NSRunningApplication?

    private static let polishPrompt = """
    你是语音输入的后处理助手。把用户口述的内容整理成清晰、自然、可直接发送的书面文字：
    - 去掉语气词、重复、明显口误；
    - 保留原意、称呼、数字、专有名词、代码和链接；
    - 用户说中文就输出中文，说英文就输出英文；
    - 不要添加原文没有的信息；
    - 只输出最终文本，不要解释、不要加引号、不要用代码块包裹正文。
    """

    /// 语音输入的整理不应该让用户觉得「卡住了」；超过这个时间就先插入原始转写。
    private static let polishTimeoutSeconds: TimeInterval = 8

    private init() {
        let model = VoiceTypingHUDModel()
        let voice = VoiceInputService()
        self.model = model
        self.voice = voice
        self.hud = VoiceTypingHUDController(model: model, voice: voice)
    }

    /// 录音到整理/插入这段时间里，不应该再让 ⌘3 抢麦克风。
    var isActive: Bool {
        model.phase != .idle
    }

    // MARK: - 热键

    func keyDown(_ trigger: Trigger = .shortcut) {
        guard model.phase == .idle, finalizeTask == nil, activeTrigger == nil else { return }

        // 和 ⌘3 的语音提问互斥：两边同时开 AVAudioEngine 会抢麦克风。
        if ChatPanelController.shared.viewModel.isListening
            || ChatPanelController.shared.viewModel.isTranscribing {
            return
        }

        guard let target = NSWorkspace.shared.frontmostApplication else { return }

        targetApp = target
        model.targetAppName = target.localizedName ?? "当前 App"
        model.message = ""
        model.phase = .requestingPermission
        isPressed = true
        activeTrigger = trigger
        Diagnostics.log("voice-typing: down trigger=\(trigger.name) target=\(target.localizedName ?? "unknown")")
        resetTask?.cancel()
        resetTask = nil
        hud.show()

        startTask?.cancel()
        startTask = Task { @MainActor [weak self] in
            guard let self else { return }

            if VoiceInputService.needsPermission {
                let granted = await Permissions.requestVoice()
                guard !Task.isCancelled else { return }
                guard granted.microphone && granted.speech else {
                    self.failPermission()
                    return
                }
            }

            guard !Task.isCancelled, self.isPressed, self.activeTrigger == trigger else {
                self.cancelPendingStart()
                return
            }

            let engineTerms = self.engineManager.providers.flatMap { provider in
                [provider.name] + provider.models.map(\.name)
            }

            do {
                try self.voice.start(
                    localeIdentifier: self.engineManager.voiceLocale,
                    contextualStrings: Array(engineTerms.prefix(24))
                )
                self.model.phase = .listening
                self.startMaxDurationTimer()
            } catch {
                self.fail(error.localizedDescription)
            }
        }
    }

    func keyUp(_ trigger: Trigger = .shortcut) {
        guard isPressed, activeTrigger == trigger else { return }
        Diagnostics.log("voice-typing: up trigger=\(trigger.name) phase=\(model.phase)")
        isPressed = false
        activeTrigger = nil

        switch model.phase {
        case .listening:
            finish()
        case .requestingPermission:
            // 在系统权限弹窗还没处理完就松手了：不要留下一个没有按住的录音。
            startTask?.cancel()
            startTask = nil
            cancelPendingStart()
        default:
            break
        }
    }

    // MARK: - 结束 → 转写 → 整理 → 插入

    private func finish() {
        guard model.phase == .listening else { return }
        stopMaxDurationTimer()

        let target = targetApp
        let start = startTask
        model.phase = .transcribing

        finalizeTask?.cancel()
        finalizeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.finalizeTask = nil }

            await start?.value
            self.startTask = nil

            guard self.voice.isRecording else {
                self.fail(self.voice.errorMessage ?? "录音没有开始，再按住说一次")
                return
            }

            let raw = await self.voice.finish()
            guard !Task.isCancelled else { return }

            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else {
                self.fail(self.voice.errorMessage ?? "没听出内容，再按住说一次")
                return
            }

            var finalText = cleaned
            if self.shouldPolish, let config = self.engineManager.selectedChatEngine {
                self.model.phase = .polishing
                if let polished = await self.polishWithTimeout(cleaned, using: config),
                   !polished.isEmpty {
                    finalText = polished
                }
            }

            self.model.phase = .inserting
            let result = await self.insert(finalText, into: target)
            switch result {
            case .inserted:
                self.model.phase = .done
                self.hud.hide(after: 1.0)
                self.scheduleReset(after: 1.25)
            case .noTarget:
                self.fallback(
                    finalText,
                    message: "找不到可插入的窗口，文字已放进输入框"
                )
            case .needsAccessibility:
                self.fallback(
                    finalText,
                    message: "需要辅助功能权限才能插入文字，文字已放进输入框",
                    needsAccessibility: true
                )
            }
        }
    }

    private var shouldPolish: Bool {
        UserDefaults.standard.object(forKey: "voice_typing_polish") as? Bool ?? true
    }

    private func polish(_ text: String, using config: EngineConfig) async throws -> String {
        let messages = [
            ChatMessage(role: .system, content: Self.polishPrompt),
            ChatMessage(role: .user, content: text)
        ]
        let output = try await llm.complete(messages: messages, using: config)
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func polishWithTimeout(_ text: String, using config: EngineConfig) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask { @MainActor in
                try? await self.polish(text, using: config)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(Self.polishTimeoutSeconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func insert(
        _ text: String,
        into target: NSRunningApplication?
    ) async -> InsertResult {
        guard let target, !target.isTerminated else { return .noTarget }
        guard Permissions.accessibilityTrusted else { return .needsAccessibility }

        // 权限弹窗 / HUD 都不应该改变目标；但万一焦点被挪走，插回去之前先确认一次。
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != target.processIdentifier {
            target.activate()
            var activated = false
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier {
                    activated = true
                    break
                }
            }
            guard activated else { return .noTarget }
        }

        let pasteboard = NSPasteboard.general
        let snapshot = ClipboardSnapshot(pasteboard)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let changeCount = pasteboard.changeCount

        SelectionProvider.simulatePaste()

        // 给目标 App 一点时间消费 ⌘V，再把用户原来的剪贴板放回去。
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        snapshot.restoreIfUnchanged(expected: changeCount)
        return .inserted
    }

    // MARK: - 失败与收尾

    private func fail(_ message: String) {
        model.phase = .failed
        model.message = message
        stopMaxDurationTimer()
        hud.hide(after: 1.8)
        scheduleReset(after: 2.0)
    }

    private func failPermission() {
        model.phase = .failed
        model.message = "没有麦克风或语音识别权限"
        stopMaxDurationTimer()
        hud.hide(after: 1.5)
        StatusToast.shared.show(
            message: "语音输入需要麦克风与语音识别权限",
            systemImage: "mic.slash.fill",
            tint: .orange,
            actions: [
                StatusToast.Action(title: "去授权") {
                    Task { await Permissions.grantVoice() }
                }
            ]
        )
        scheduleReset(after: 1.8)
    }

    private func cancelPendingStart() {
        guard model.phase == .requestingPermission else { return }
        model.phase = .idle
        model.targetAppName = ""
        targetApp = nil
        activeTrigger = nil
        stopMaxDurationTimer()
        hud.hide()
    }

    private func fallback(
        _ text: String,
        message: String,
        needsAccessibility: Bool = false
    ) {
        model.phase = .failed
        model.message = message
        hud.hide(after: 1.0)
        ChatPanelController.shared.presentDictationFallback(
            text: text,
            message: message,
            needsAccessibility: needsAccessibility
        )
        scheduleReset(after: 1.5)
    }

    private func scheduleReset(after seconds: TimeInterval) {
        resetTask?.cancel()
        resetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.resetToIdle()
        }
    }

    private func resetToIdle() {
        guard finalizeTask == nil else { return }
        stopMaxDurationTimer()
        model.phase = .idle
        model.message = ""
        model.targetAppName = ""
        targetApp = nil
        isPressed = false
        activeTrigger = nil
        startTask = nil
        voice.cancel()
        hud.hide()
    }

    private func startMaxDurationTimer() {
        maxDurationTask?.cancel()
        maxDurationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(VoiceInputService.maxRecordingSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            guard let self, self.model.phase == .listening else { return }
            self.isPressed = false
            self.activeTrigger = nil
            self.finish()
        }
    }

    private func stopMaxDurationTimer() {
        maxDurationTask?.cancel()
        maxDurationTask = nil
    }
}
