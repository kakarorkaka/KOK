//
//  VoiceTypingController.swift
//  KoK
//
//  说话落字：和「语音提问」共用同一套系统识别，但结果不打开面板，
//  而是把整理后的文字直接插回当前光标。
//
//  第一版的范围刻意很小：
//  - 点按 Fn 开始/再点结束（可设为按住）；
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

    /// Fn 的两种触发方式：点按开关（和 Typeless 一样）或按住说话。
    enum FnMode: String, CaseIterable, Identifiable {
        case toggle
        case hold

        var id: String { rawValue }

        var title: String {
            switch self {
            case .toggle: return "点按开始 / 再按结束"
            case .hold: return "按住说话"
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
    private let engineManager = EngineManager.shared
    private let escapeMonitor = VoiceEscapeMonitor()

    private var startTask: Task<Void, Never>?
    private var finalizeTask: Task<Void, Never>?
    private var finalizeTaskId: UUID?
    private var resetTask: Task<Void, Never>?
    private var maxDurationTask: Task<Void, Never>?
    private var preparingHUDTask: Task<Void, Never>?
    private var isPressed = false
    private var targetApp: NSRunningApplication?
    private var recordingStartedAt: Date?

    /// 语音输入的整理不应该让用户觉得「卡住了」；超过这个时间就先插入原始转写。
    private static let polishTimeoutSeconds: TimeInterval = 8
    /// 内置 ASR 的签名 + 握手通常只要几百毫秒；这么快就弹「准备中」HUD
    /// 会变成一闪而过的干扰。等到真正超过这个时长，再显示等待状态。
    static let preparingHUDDelay: TimeInterval = 0.5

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

    static var storedModeRawValue: String {
        UserDefaults.standard.string(forKey: "voice_typing_fn_mode") ?? ""
    }

    private var fnMode: FnMode {
        FnMode(rawValue: Self.storedModeRawValue) ?? .toggle
    }

    // MARK: - 热键

    private func beginSession() {
        guard model.phase == .idle, finalizeTask == nil, !isPressed else { return }

        // 和 ⌘3 的语音提问互斥：两边同时开 AVAudioEngine 会抢麦克风。
        if ChatPanelController.shared.viewModel.isListening
            || ChatPanelController.shared.viewModel.isTranscribing {
            return
        }

        guard let target = NSWorkspace.shared.frontmostApplication else { return }

        targetApp = target
        model.targetAppName = target.localizedName ?? "当前 App"
        model.message = ""
        // 权限已经拿到时不要先进入「等待授权」——否则 HUD 会在每次 Fn 开始时
        // 闪一下「请在系统弹窗中允许…」，看起来像每次都要重新授权。
        model.phase = Self.initialPhase(needsPermission: VoiceInputService.needsPermission)
        isPressed = true
        recordingStartedAt = nil
        let isToggle = fnMode == .toggle
        let triggerLabel = VoiceShortcutManager.shared.shortcut.displayString
        let escapeHint = Permissions.accessibilityTrusted ? " · Esc 取消" : ""
        model.finishHint = (isToggle ? "再按 \(triggerLabel) 结束" : "松开后插入光标") + escapeHint
        Diagnostics.log("voice-typing: down target=\(target.localizedName ?? "unknown")")
        resetTask?.cancel()
        resetTask = nil
        preparingHUDTask?.cancel()
        preparingHUDTask = nil
        // 已授权时先不弹「准备中」：开始录音后再显示 listening HUD。
        // 只有真的需要系统授权弹窗时才马上显示「等待授权」。
        if model.phase == .requestingPermission || fnMode == .hold {
            hud.show()
        }
        escapeMonitor.start { [weak self] in
            self?.cancel()
        }

        startTask?.cancel()
        startTask = Task { @MainActor [weak self] in
            guard let self else { return }

            if VoiceInputService.needsPermission {
                let granted = await Permissions.requestVoice(
                    includeSpeech: VoiceInputService.requiresSpeechPermission
                )
                guard !Task.isCancelled else { return }
                guard VoiceInputService.permissionGranted(
                    microphone: granted.microphone,
                    speech: granted.speech
                ) else {
                    self.failPermission()
                    return
                }
            }

            guard !Task.isCancelled, self.isPressed else {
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

            self.model.phase = .preparing
            if isToggle {
                // 点按模式：授权弹窗已结束，收起等待提示；快速启动时不闪「准备中」。
                self.hud.hide()
                self.schedulePreparingHUDIfNeeded()
            }
            // 按住模式保留真实的「准备中」：提前开口会丢掉开头几字。

            do {
                try await self.voice.start(
                    localeIdentifier: self.engineManager.voiceLocale,
                    contextualStrings: Array(hints.prefix(24))
                )
                guard !Task.isCancelled else {
                    self.voice.cancel()
                    return
                }
                self.cancelPreparingHUDTask()
                self.recordingStartedAt = Date()
                self.model.phase = .listening
                if !self.hud.isVisible { self.hud.show() }
                self.startMaxDurationTimer()
            } catch {
                guard !Task.isCancelled else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    private func endSession() {
        guard isPressed else { return }
        Diagnostics.log("voice-typing: up phase=\(model.phase)")
        isPressed = false

        switch model.phase {
        case .listening:
            finish()
        case .requestingPermission, .preparing:
            // 在系统权限弹窗/识别器还在准备时松手了：不要留下一个没有按住的录音。
            startTask?.cancel()
            startTask = nil
            cancelPendingStart()
        default:
            break
        }
    }

    // MARK: - Fn 入口
    // Fn 是单独监听的，按键的按下/松开最终都会落到这里。

    func voiceShortcutDown() {
        // 转写 / 整理期间再按一次快捷键 = 收回这次听写，不插入、不写历史。
        if model.phase == .transcribing || model.phase == .polishing {
            cancel()
            return
        }
        switch fnMode {
        case .toggle:
            if model.phase == .idle, finalizeTask == nil {
                beginSession()
            } else if isPressed,
                      model.phase == .requestingPermission || model.phase == .preparing || model.phase == .listening {
                endSession()
            }
        case .hold:
            beginSession()
        }
    }

    func voiceShortcutUp() {
        guard fnMode == .hold else { return }
        endSession()
    }

    /// 进入 Fn 会话时 HUD 的起始阶段。
    ///
    /// 已经授权时直接进入「准备中」；只有真的还需要弹系统权限框时才显示
    /// 「等待授权」。否则 HUD 会在每次 Fn 开始时闪一下授权提示。
    static func initialPhase(needsPermission: Bool) -> VoiceTypingPhase {
        needsPermission ? .requestingPermission : .preparing
    }

    /// Fn 监听被关闭（用户关了开关）时，收掉正在进行的 Fn 会话。
    func functionKeyMonitorStopped() {
        endSession()
    }

    // MARK: - 结束 → 转写 → 整理 → 插入

    private func finish() {
        guard model.phase == .listening else { return }
        stopMaxDurationTimer()

        let target = targetApp
        let start = startTask
        let releaseAt = Date()
        let recordingStart = recordingStartedAt
        model.phase = .transcribing
        model.finishHint = "再按 \(VoiceShortcutManager.shared.shortcut.displayString) 取消"

        finalizeTask?.cancel()
        let taskId = UUID()
        finalizeTaskId = taskId
        finalizeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                // 取消后用户可能立刻开始下一轮；旧任务不能清掉新任务的引用。
                if self.finalizeTaskId == taskId {
                    self.finalizeTask = nil
                    self.finalizeTaskId = nil
                }
            }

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
                let context = VoicePolishContext(
                    level: VoicePolishLevel.current(),
                    appName: target?.localizedName,
                    bundleIdentifier: target?.bundleIdentifier,
                    terms: VoiceDictionaryStore.shared.terms,
                    appToneEnabled: self.appToneEnabled
                )
                let llmStart = Date()
                let outcome = await VoicePolishFlow.run(
                    raw: cleaned,
                    context: context,
                    config: config,
                    disableThinking: self.cleanupDisableThinking,
                    timeout: Self.polishTimeoutSeconds
                )
                llmLatency = Date().timeIntervalSince(llmStart)
                usage = outcome.usage
                if let polished = outcome.text, !polished.isEmpty {
                    finalText = polished
                    aiApplied = finalText != cleaned
                }
                if outcome.failure != nil || outcome.repairAttempted {
                    Diagnostics.log(
                        "voice-typing: polish level=\(context.level.rawValue) repairAttempted=\(outcome.repairAttempted) fallback=\(outcome.failure != nil)"
                    )
                }
            }

            guard !Task.isCancelled else { return }
            VoiceHistoryStore.shared.add(
                text: finalText,
                targetApp: target?.localizedName ?? ""
            )

            self.escapeMonitor.stop()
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
        cancelPreparingHUDTask()
        model.phase = .failed
        model.message = message
        model.finishHint = "再按 \(VoiceShortcutManager.shared.shortcut.displayString) 再试一次"
        stopMaxDurationTimer()
        escapeMonitor.stop()
        if !hud.isVisible { hud.show() }
        hud.hide(after: 1.8)
        scheduleReset(after: 2.0)
    }

    private func failPermission() {
        model.phase = .failed
        model.message = VoiceInputService.requiresSpeechPermission
            ? "没有麦克风或语音识别权限"
            : "没有麦克风权限"
        model.finishHint = "再按 \(VoiceShortcutManager.shared.shortcut.displayString) 再试一次"
        stopMaxDurationTimer()
        escapeMonitor.stop()
        hud.hide(after: 1.5)
        StatusToast.shared.show(
            message: VoiceInputService.requiresSpeechPermission
                ? "语音输入需要麦克风与语音识别权限"
                : "语音输入需要麦克风权限",
            systemImage: "mic.slash.fill",
            tint: KOKColor.warning,
            actions: [
                StatusToast.Action(title: "去授权") {
                    Task { await Permissions.grantVoice() }
                }
            ]
        )
        scheduleReset(after: 1.8)
    }

    private func cancelPendingStart() {
        guard model.phase == .requestingPermission || model.phase == .preparing else { return }
        cancelPreparingHUDTask()
        model.phase = .idle
        model.targetAppName = ""
        model.finishHint = ""
        targetApp = nil
        recordingStartedAt = nil
        stopMaxDurationTimer()
        escapeMonitor.stop()
        hud.hide()
    }

    /// Esc / 再按 Fn 取消当前这轮语音：不落字、不写历史、不把半截转写塞进面板。
    /// 开始向目标 App 插入之后不再取消，避免「文字已经出去但界面说没插入」。
    private func cancel() {
        switch model.phase {
        case .listening, .requestingPermission, .preparing, .transcribing, .polishing:
            break
        case .idle, .inserting, .done, .failed:
            return
        }
        Diagnostics.log("voice-typing: cancel")

        startTask?.cancel()
        startTask = nil
        cancelPreparingHUDTask()
        finalizeTask?.cancel()
        finalizeTask = nil
        finalizeTaskId = nil
        stopMaxDurationTimer()
        escapeMonitor.stop()
        voice.cancel()

        isPressed = false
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
        cancelPreparingHUDTask()
        stopMaxDurationTimer()
        model.phase = .idle
        model.message = ""
        model.targetAppName = ""
        model.finishHint = ""
        targetApp = nil
        isPressed = false
        recordingStartedAt = nil
        startTask = nil
        escapeMonitor.stop()
        voice.cancel()
        hud.hide()
    }

    private func schedulePreparingHUDIfNeeded() {
        preparingHUDTask?.cancel()
        preparingHUDTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.preparingHUDDelay * 1_000_000_000))
            guard !Task.isCancelled,
                  let self,
                  self.isPressed,
                  self.model.phase == .preparing else { return }
            self.hud.show()
            self.preparingHUDTask = nil
        }
    }

    private func cancelPreparingHUDTask() {
        preparingHUDTask?.cancel()
        preparingHUDTask = nil
    }

    private func startMaxDurationTimer() {
        maxDurationTask?.cancel()
        maxDurationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(VoiceInputService.maxRecordingSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            guard let self, self.model.phase == .listening else { return }
            self.isPressed = false
            self.finish()
        }
    }

    private func stopMaxDurationTimer() {
        maxDurationTask?.cancel()
        maxDurationTask = nil
    }
}
