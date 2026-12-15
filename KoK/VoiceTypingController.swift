//
//  VoiceTypingController.swift
//  KoK
//
//  说话落字：和「语音提问」共用同一套系统识别，但结果不打开面板，
//  而是把整理后的文字直接插回当前光标。
//
//  第一版的范围刻意很小：
//  - 按住 ⌥V，或点按 Fn 开始/再点结束；
//  - 可选地用当前对话引擎做一次轻量整理；
//  - 通过剪贴板 + ⌘V 插入目标 App，插入失败就把文字放回 KoK 输入框。
//

import AppKit
import Carbon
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

    /// Fn 的两种触发方式：点按开关（和 Typeless 一样）或按住说话。
    enum FnMode: String, CaseIterable, Identifiable {
        case toggle
        case hold

        var id: String { rawValue }

        var title: String {
            switch self {
            case .toggle: return "点按 Fn 开始 / 结束"
            case .hold: return "按住 Fn 说话"
            }
        }
    }

    private enum InsertResult {
        case inserted
        case noTarget
        case needsAccessibility
        case secureInput
    }

    let model: VoiceTypingHUDModel
    let voice: VoiceInputService

    private let hud: VoiceTypingHUDController
    private let llm = LLMClient()
    private let engineManager = EngineManager.shared
    private let escapeMonitor = VoiceEscapeMonitor()

    private var startTask: Task<Void, Never>?
    private var finalizeTask: Task<Void, Never>?
    private var resetTask: Task<Void, Never>?
    private var maxDurationTask: Task<Void, Never>?
    private var isPressed = false
    private var activeTrigger: Trigger?
    private var targetApp: NSRunningApplication?
    private var recordingStartedAt: Date?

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

    private var fnMode: FnMode {
        let raw = UserDefaults.standard.string(forKey: "voice_typing_fn_mode") ?? ""
        return FnMode(rawValue: raw) ?? .toggle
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
        recordingStartedAt = nil
        let isToggle = trigger == .functionKey && fnMode == .toggle
        let escapeHint = Permissions.accessibilityTrusted ? " · Esc 取消" : ""
        model.finishHint = (isToggle ? "再按 Fn 结束" : "松开后插入光标") + escapeHint
        Diagnostics.log("voice-typing: down trigger=\(trigger.name) target=\(target.localizedName ?? "unknown")")
        resetTask?.cancel()
        resetTask = nil
        hud.show()
        escapeMonitor.start { [weak self] in
            self?.cancel()
        }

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
            var seen = Set<String>()
            let hints = (VoiceDictionaryStore.shared.terms + engineTerms).filter {
                seen.insert($0.lowercased()).inserted
            }

            do {
                try self.voice.start(
                    localeIdentifier: self.engineManager.voiceLocale,
                    contextualStrings: Array(hints.prefix(24))
                )
                self.recordingStartedAt = Date()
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

    // MARK: - Fn 入口
    // Fn 是单独监听的，按键的按下/松开最终都会落到这里。

    func functionKeyDown() {
        switch fnMode {
        case .toggle:
            if model.phase == .idle, finalizeTask == nil {
                keyDown(.functionKey)
            } else if activeTrigger == .functionKey,
                      model.phase == .requestingPermission || model.phase == .listening {
                keyUp(.functionKey)
            }
        case .hold:
            keyDown(.functionKey)
        }
    }

    func functionKeyUp() {
        guard fnMode == .hold else { return }
        keyUp(.functionKey)
    }

    /// Fn 监听被关闭（用户关了开关）时，收掉正在进行的 Fn 会话。
    func functionKeyMonitorStopped() {
        keyUp(.functionKey)
    }

    // MARK: - 结束 → 转写 → 整理 → 插入

    private func finish() {
        guard model.phase == .listening else { return }
        stopMaxDurationTimer()
        escapeMonitor.stop()

        let target = targetApp
        let start = startTask
        let releaseAt = Date()
        let recordingStart = recordingStartedAt
        model.phase = .transcribing

        finalizeTask?.cancel()
        finalizeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.finalizeTask = nil }

            await start?.value
            self.startTask = nil

            guard self.voice.isRecording else {
                self.fail(self.voice.errorMessage ?? "录音没有开始，再说一次")
                return
            }

            let sttStart = Date()
            let raw = await self.voice.finish()
            let sttEnd = Date()
            guard !Task.isCancelled else { return }

            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else {
                self.recordMetric(
                    target: target,
                    recordingStart: recordingStart,
                    releaseAt: releaseAt,
                    sttStart: sttStart,
                    sttEnd: sttEnd,
                    llmLatency: nil,
                    insertLatency: nil,
                    usage: nil,
                    rawChars: 0,
                    finalChars: nil,
                    modelName: nil,
                    disabledThinking: nil,
                    usedAI: false,
                    aiApplied: false,
                    outcome: .emptyTranscript
                )
                self.fail(self.voice.errorMessage ?? "没听出内容，再说一次")
                return
            }

            var finalText = cleaned
            var usage: LLMUsage?
            var llmLatency: TimeInterval?
            var modelName: String?
            var disabledThinking: Bool?
            var usedAI = false
            var aiApplied = false

            if self.shouldPolish, let config = self.engineManager.voiceCleanupEngine {
                usedAI = true
                modelName = config.modelName
                disabledThinking = self.cleanupDisableThinking
                self.model.phase = .polishing
                let llmStart = Date()
                let completion = await self.polishWithTimeout(cleaned, using: config, target: target)
                llmLatency = Date().timeIntervalSince(llmStart)
                usage = completion?.usage
                if let polished = completion?.text, !polished.isEmpty {
                    finalText = polished
                    aiApplied = true
                }
            }

            VoiceHistoryStore.shared.add(
                text: finalText,
                targetApp: target?.localizedName ?? ""
            )

            self.model.phase = .inserting
            let insertStart = Date()
            let result = await self.insert(finalText, into: target)
            let insertLatency = Date().timeIntervalSince(insertStart)

            let outcome: VoiceDictationOutcome
            let fallbackMessage: String?
            let needsAccessibility: Bool
            switch result {
            case .inserted:
                outcome = .inserted
                fallbackMessage = nil
                needsAccessibility = false
            case .noTarget:
                outcome = .fallbackNoTarget
                fallbackMessage = "找不到可插入的窗口，文字已放进输入框"
                needsAccessibility = false
            case .needsAccessibility:
                outcome = .fallbackAccessibility
                fallbackMessage = "需要辅助功能权限才能插入文字，文字已放进输入框"
                needsAccessibility = true
            case .secureInput:
                outcome = .fallbackSecureInput
                fallbackMessage = "当前 App 开启了安全输入，无法模拟粘贴；文字已放进输入框"
                needsAccessibility = false
            }

            self.recordMetric(
                target: target,
                recordingStart: recordingStart,
                releaseAt: releaseAt,
                sttStart: sttStart,
                sttEnd: sttEnd,
                llmLatency: llmLatency,
                insertLatency: insertLatency,
                usage: usage,
                rawChars: cleaned.count,
                finalChars: finalText.count,
                modelName: modelName,
                disabledThinking: disabledThinking,
                usedAI: usedAI,
                aiApplied: aiApplied,
                outcome: outcome
            )

            switch result {
            case .inserted:
                self.model.phase = .done
                self.hud.hide(after: 1.0)
                self.scheduleReset(after: 1.25)
            case .noTarget, .needsAccessibility, .secureInput:
                self.fallback(
                    finalText,
                    message: fallbackMessage ?? "文字已放进输入框",
                    needsAccessibility: needsAccessibility
                )
            }
        }
    }

    private func recordMetric(
        target: NSRunningApplication?,
        recordingStart: Date?,
        releaseAt: Date,
        sttStart: Date,
        sttEnd: Date,
        llmLatency: TimeInterval?,
        insertLatency: TimeInterval?,
        usage: LLMUsage?,
        rawChars: Int?,
        finalChars: Int?,
        modelName: String?,
        disabledThinking: Bool?,
        usedAI: Bool,
        aiApplied: Bool,
        outcome: VoiceDictationOutcome
    ) {
        let metric = VoiceDictationMetric(
            id: UUID(),
            createdAt: Date(),
            targetApp: target?.localizedName ?? "",
            modelName: modelName,
            inputTokens: usage?.inputTokens,
            outputTokens: usage?.outputTokens,
            cachedInputTokens: usage?.cachedInputTokens,
            reasoningTokens: usage?.reasoningTokens,
            rawChars: rawChars,
            finalChars: finalChars,
            speechDuration: recordingStart.map { releaseAt.timeIntervalSince($0) },
            sttLatency: sttEnd.timeIntervalSince(sttStart),
            llmLatency: llmLatency,
            insertLatency: insertLatency,
            totalLatency: Date().timeIntervalSince(releaseAt),
            outcome: outcome,
            usedAI: usedAI,
            aiApplied: aiApplied,
            disabledThinking: disabledThinking
        )
        VoiceMetricsStore.shared.record(metric)
    }

    private var shouldPolish: Bool {
        UserDefaults.standard.object(forKey: "voice_typing_polish") as? Bool ?? true
    }

    private var appToneEnabled: Bool {
        UserDefaults.standard.object(forKey: "voice_typing_app_tone") as? Bool ?? true
    }

    private var cleanupDisableThinking: Bool {
        UserDefaults.standard.object(forKey: "voice_typing_disable_thinking") as? Bool ?? true
    }

    private func systemPrompt(for target: NSRunningApplication?) -> String {
        var prompt = Self.polishPrompt

        let terms = VoiceDictionaryStore.shared.terms
        if !terms.isEmpty {
            prompt += "\n\n用户自定义词典（出现这些词时优先按此拼写，不要擅自替换）：\n"
            prompt += terms.prefix(50).joined(separator: "、")
        }

        if appToneEnabled {
            prompt += "\n\n" + toneInstruction(for: target)
        }

        return prompt
    }

    /// Typeless 会按目标 App 调语气；这里先做一套内置映射，
    /// 不引入额外的设置负担。用户词典和这层提示都只在本机拼进请求里。
    private func toneInstruction(for target: NSRunningApplication?) -> String {
        guard let target, let name = target.localizedName, !name.isEmpty else {
            return "当前没有可靠的目标 App 信息。请输出自然、清晰、可直接发送的书面语。"
        }

        let id = (target.bundleIdentifier ?? "").lowercased()
        let lowerName = name.lowercased()

        let mailTokens = ["mail", "outlook", "邮件", "foxmail", "spark"]
        let chatTokens = ["wechat", "微信", "slack", "telegram", "discord", "whatsapp", "messages", "imessage", "qq"]
        let codeTokens = ["xcode", "terminal", "iterm", "vscode", "visual studio code", "cursor", "warp"]
        let docTokens = ["notes", "备忘录", "obsidian", "notion", "bear", "pages", "word"]

        if mailTokens.contains(where: { id.contains($0) || lowerName.contains($0) }) {
            return "当前目标 App：\(name)（邮件/正式沟通）。语气正式、结构清晰，避免口语、俚语和随意的缩写。"
        }
        if chatTokens.contains(where: { id.contains($0) || lowerName.contains($0) }) {
            return "当前目标 App：\(name)（即时通讯）。语气自然、口语化、简洁，像平时聊天，不要过度书面化。"
        }
        if codeTokens.contains(where: { id.contains($0) || lowerName.contains($0) }) {
            return "当前目标 App：\(name)（代码/终端）。保留代码、命令、标识符、日志、路径和数字，不要擅自格式化或改写命令。"
        }
        if docTokens.contains(where: { id.contains($0) || lowerName.contains($0) }) {
            return "当前目标 App：\(name)（笔记/文档）。结构清晰、分句自然，必要时用短段落或列表表达。"
        }
        return "当前目标 App：\(name)。根据该 App 的使用场景，选择自然、合适的语气。"
    }

    private func polish(
        _ text: String,
        using config: EngineConfig,
        target: NSRunningApplication?
    ) async throws -> LLMCompletion {
        let messages = [
            ChatMessage(role: .system, content: systemPrompt(for: target)),
            ChatMessage(role: .user, content: text)
        ]
        let completion = try await llm.completeWithUsage(
            messages: messages,
            using: config,
            disableThinking: cleanupDisableThinking
        )
        return LLMCompletion(
            text: completion.text.trimmingCharacters(in: .whitespacesAndNewlines),
            usage: completion.usage
        )
    }

    private func polishWithTimeout(
        _ text: String,
        using config: EngineConfig,
        target: NSRunningApplication?
    ) async -> LLMCompletion? {
        await withTaskGroup(of: LLMCompletion?.self) { group in
            group.addTask { @MainActor in
                try? await self.polish(text, using: config, target: target)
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
        guard !IsSecureEventInputEnabled() else { return .secureInput }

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
        // 不阻塞 HUD：文字已经粘贴，恢复剪贴板可以后台做；这样不会让「已插入」白等 1.2 秒。
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            snapshot.restoreIfUnchanged(expected: changeCount)
        }
        return .inserted
    }

    // MARK: - 失败与收尾

    private func fail(_ message: String) {
        model.phase = .failed
        model.message = message
        stopMaxDurationTimer()
        escapeMonitor.stop()
        hud.hide(after: 1.8)
        scheduleReset(after: 2.0)
    }

    private func failPermission() {
        model.phase = .failed
        model.message = "没有麦克风或语音识别权限"
        stopMaxDurationTimer()
        escapeMonitor.stop()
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
        model.finishHint = ""
        targetApp = nil
        recordingStartedAt = nil
        activeTrigger = nil
        stopMaxDurationTimer()
        escapeMonitor.stop()
        hud.hide()
    }

    /// Esc 取消当前这轮语音：不落字、不写历史、不把半截转写塞进面板。
    /// 只处理录音/等权限阶段；转写中或已经插入的阶段不在这里硬取消。
    private func cancel() {
        guard model.phase == .listening || model.phase == .requestingPermission else { return }
        Diagnostics.log("voice-typing: cancel")

        startTask?.cancel()
        startTask = nil
        finalizeTask?.cancel()
        finalizeTask = nil
        stopMaxDurationTimer()
        escapeMonitor.stop()
        voice.cancel()

        isPressed = false
        activeTrigger = nil
        targetApp = nil
        recordingStartedAt = nil
        model.phase = .idle
        model.message = ""
        model.targetAppName = ""
        model.finishHint = ""
        hud.hide()
    }

    private func fallback(
        _ text: String,
        message: String,
        needsAccessibility: Bool = false
    ) {
        model.phase = .failed
        model.message = message
        escapeMonitor.stop()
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
        model.finishHint = ""
        targetApp = nil
        isPressed = false
        activeTrigger = nil
        recordingStartedAt = nil
        startTask = nil
        escapeMonitor.stop()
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
