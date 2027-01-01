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

    /// 智能模式的长按由提问面板接管，听写始终沿用点按开关。
    enum FnMode: String, CaseIterable, Identifiable {
        case smart
        case toggle
        case hold

        var id: String { rawValue }

        var title: String {
            switch self {
            case .smart: return "点按听写 · 按住问 AI"
            case .toggle: return "仅点按听写"
            case .hold: return "仅按住听写"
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
    private var practiceID: UUID?
    private var caretTask: Task<DictationFocus, Never>?
    private var initialInputCounts: [UInt32] = []

    private static func inputCounts() -> [UInt32] {
        // 有的键盘把 Fn 上报为 keyDown，不能将结束听写本身视为改动光标。
        let keys = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        let mouse: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        return mouse.map { CGEventSource.counterForEventType(.combinedSessionState, eventType: $0) }
            + [keys &- FunctionKeyMonitor.shared.fnKeyDownCount]
    }
    private var recordingStartedAt: TimeInterval?
    private var pressedAt: TimeInterval = 0
    private var hudRequestLatency: TimeInterval?
    private var recorderReadyLatency: TimeInterval?
    private var finishFeedbackLatency: TimeInterval?

    /// 语音输入的整理不应该让用户觉得「卡住了」；超过这个时间就先插入原始转写。
    private static let polishTimeoutSeconds: TimeInterval = 8
    /// 交给整理流程自身的预算略小于硬截止时间：正常情况下流程先按预算退回原文，
    /// 只有它没能按时返回（底层请求不响应取消等）才由硬截止兜底。
    private static let polishRequestBudgetSeconds: TimeInterval = 7.5
    /// 等待识别收尾的最长时间。各识别服务自己会先收尾；这里只拦住收尾调用卡住不返回，
    /// 到点后保留已经听到的内容，交给用户核对，绝不无限停在「正在转写」。
    private static let transcriptionTimeoutSeconds: TimeInterval = 10
    /// 快速启动直接显示听写；连接较慢时也要在一轮交互内反馈，不能假装已经开录。
    static let preparingHUDDelay: TimeInterval = 0.06

    private func showHUD() {
        if hudRequestLatency == nil {
            hudRequestLatency = ProcessInfo.processInfo.systemUptime - pressedAt
        }
        hud.show()
    }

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
        FnMode.resolve(Self.storedModeRawValue, for: VoiceShortcutManager.shared.shortcut)
    }

    // MARK: - 热键

    private var activeAction: VoiceActionBinding?
    private var triggerName: String {
        activeAction?.shortcut?.displayString ?? VoiceShortcutManager.shared.shortcut.displayString
    }

    func actionDown(_ action: VoiceActionBinding) {
        if model.phase == .done || model.phase == .failed { resetToIdle() }
        if activeAction?.id == action.id, model.phase == .transcribing || model.phase == .polishing {
            cancel()
            return
        }
        beginSession(action: action)
    }

    func actionUp(_ id: UUID) {
        guard activeAction?.id == id else { return }
        endSession()
    }

    func cancelAction(_ id: UUID?) {
        guard let activeAction, id == nil || activeAction.id == id else { return }
        cancel()
    }

    private func beginSession(action: VoiceActionBinding? = nil) {
        let keyDown = ProcessInfo.processInfo.systemUptime
        guard model.phase == .idle, finalizeTask == nil, !isPressed else { return }

        // 和 ⌘3 的语音提问互斥：两边同时开 AVAudioEngine 会抢麦克风。
        if ScreenshotCapture.isActive || LongScreenshotController.shared.isActive
            || ActionPanelController.shared.recordingSpeech
            || ChatPanelController.shared.hasPendingChatPress
            || ChatPanelController.shared.viewModel.isListening
            || ChatPanelController.shared.viewModel.isTranscribing {
            return
        }

        guard let target = NSWorkspace.shared.frontmostApplication else { return }

        if let action {
            do { try action.verify(backend: VoiceRecognitionSettings.backend, config: engineManager.selectedChatEngine) }
            catch {
                StatusToast.shared.show(message: error.localizedDescription, systemImage: "exclamationmark.triangle", tint: KOKColor.warning)
                return
            }
        }
        activeAction = action
        model.translating = action?.plan.translates == true
        pressedAt = keyDown
        hudRequestLatency = nil
        recorderReadyLatency = nil
        finishFeedbackLatency = nil
        targetApp = target
        // 焦点读取可能被来源应用阻塞，与准备录音并行，不能拖慢首字。
        let pid = target.processIdentifier
        initialInputCounts = Self.inputCounts()
        practiceID = action == nil && pid == ProcessInfo.processInfo.processIdentifier ? VoicePractice.shared.focusedID : nil
        let readsCaret = practiceID == nil && (action == nil || action?.plan.delivery == .insert)
        caretTask = readsCaret ? Task.detached(priority: .userInitiated) { DictationFocus.read(pid: pid) } : nil
        model.targetAppName = target.localizedName ?? "当前 App"
        model.message = ""
        // 权限已经拿到时不要先进入「等待授权」——否则 HUD 会在每次 Fn 开始时
        // 闪一下「请在系统弹窗中允许…」，看起来像每次都要重新授权。
        model.phase = Self.initialPhase(needsPermission: VoiceInputService.needsPermission)
        isPressed = true
        recordingStartedAt = nil
        let isToggle = action == nil && fnMode != .hold
        let triggerLabel = triggerName
        let escapeHint = Permissions.accessibilityTrusted ? " · Esc 取消" : ""
        model.finishHint = (isToggle ? "再按 \(triggerLabel) 结束" : "松开后插入光标") + escapeHint
        if let action {
            let delivery: String
            switch action.plan.delivery {
            case .preview: delivery = "预览"
            case .insert: delivery = "插入"
            case .copy: delivery = "复制"
            }
            let output = action.plan.translates ? "英文" : action.plan.isTodo ? "待办" : "中文"
            model.finishHint = "松开后\(delivery)\(output)" + escapeHint
        }
        Diagnostics.log("voice-typing: down target=\(target.localizedName ?? "unknown")")
        resetTask?.cancel()
        resetTask = nil
        preparingHUDTask?.cancel()
        preparingHUDTask = nil
        // 已授权时先不弹「准备中」：开始录音后再显示 listening HUD。
        // 只有真的需要系统授权弹窗时才马上显示「等待授权」。
        if model.phase == .requestingPermission || !isToggle {
            showHUD()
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

            guard !Task.isCancelled, self.isPressed else { return }
            let hints = VoiceDictionaryStore.shared.contextualStrings()

            self.model.phase = .preparing
            if isToggle, !self.hud.isVisible {
                self.schedulePreparingHUDIfNeeded()
            }
            // 按住模式保留真实的「准备中」：提前开口会丢掉开头几字。

            do {
                try action?.verify(backend: VoiceRecognitionSettings.backend, config: self.engineManager.selectedChatEngine)
                try await self.voice.start(
                    localeIdentifier: action == nil ? self.engineManager.voiceLocale : VoiceLocale.chinese.rawValue,
                    contextualStrings: hints
                )
                // 取消时会同步停止识别器。旧启动任务恢复后不能取消下一轮。
                guard !Task.isCancelled else { return }
                self.cancelPreparingHUDTask()
                self.recorderReadyLatency = ProcessInfo.processInfo.systemUptime - self.pressedAt
                self.recordingStartedAt = ProcessInfo.processInfo.systemUptime
                self.model.phase = .listening
                if !self.hud.isVisible { self.showHUD() }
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

    /// 打断上一次结束提示，不能中断一个仍在处理的动作。
    func prepareForFnPress() -> Bool {
        if model.phase == .done || model.phase == .failed { resetToIdle() }
        return activeAction == nil && model.phase != .inserting
    }

    /// 第二次按键松开时，上一轮可能刚好完成。只允许结束，不能重新开录。
    func finishFnDictation() {
        guard activeAction == nil else { return }
        switch model.phase {
        case .requestingPermission, .preparing, .listening: endSession()
        case .transcribing, .polishing: cancel()
        case .idle, .inserting, .done, .failed: break
        }
    }

    func voiceShortcutDown() {
        if model.phase == .done || model.phase == .failed { resetToIdle() }
        guard activeAction == nil else { return }
        // 转写 / 整理期间再按一次快捷键 = 收回这次听写，不插入、不写历史。
        if model.phase == .transcribing || model.phase == .polishing {
            cancel()
            return
        }
        switch fnMode {
        case .smart, .toggle:
            if model.phase == .idle, finalizeTask == nil {
                beginSession()
            } else if isPressed,
                      model.phase == .requestingPermission || model.phase == .preparing || model.phase == .listening {
                // 普通组合键再次点按结束时会多一个 keyDown。
                if case .hotKey = VoiceShortcutManager.shared.shortcut, !initialInputCounts.isEmpty {
                    initialInputCounts[initialInputCounts.count - 1] &+= 1
                }
                endSession()
            }
        case .hold:
            beginSession()
        }
    }

    func voiceShortcutUp() {
        guard activeAction == nil, fnMode == .hold else { return }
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
        guard activeAction == nil else { return }
        // 停用监听不是按键松开，不能把正在说的半句话写进目标应用。
        cancel()
    }

    // MARK: - 结束 → 转写 → 整理 → 插入

    private func finish() {
        let releaseAt = ProcessInfo.processInfo.systemUptime
        guard model.phase == .listening else { return }
        stopMaxDurationTimer()

        let target = targetApp
        let practice = practiceID
        let caret = caretTask
        let start = startTask
        let recordingStart = recordingStartedAt
        model.phase = .transcribing
        model.finishHint = "再按 \(triggerName) 取消"
        finishFeedbackLatency = ProcessInfo.processInfo.systemUptime - releaseAt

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
            guard !Task.isCancelled, self.finalizeTaskId == taskId else { return }
            self.startTask = nil

            guard self.voice.isRecording else {
                self.fail(self.voice.errorMessage ?? "录音没有开始，再说一次")
                return
            }

            let sttStart = ProcessInfo.processInfo.systemUptime
            let transcription = await VoiceRecoveryPolicy.runWithDeadline(seconds: Self.transcriptionTimeoutSeconds) { [weak self] in
                guard let self else { return "" }
                return await self.voice.finish()
            }
            let sttEnd = ProcessInfo.processInfo.systemUptime
            guard !Task.isCancelled, self.finalizeTaskId == taskId else { return }

            let raw: String
            switch transcription {
            case .value(let text):
                raw = text
            case .expired, .cancelled:
                // 收尾卡住：先留住屏幕上已经听到的文字，再停掉识别器。
                let retained = self.voice.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                self.voice.cancel()
                if retained.isEmpty {
                    self.fail("语音识别收尾超时，请再说一次")
                } else {
                    // 同「识别中断」：不整理、不自动插入、不写历史，留给用户核对。
                    self.recordMetric(
                        target: target, recordingStart: recordingStart, releaseAt: releaseAt,
                        sttStart: sttStart, sttEnd: sttEnd, llmLatency: nil, insertLatency: nil,
                        usage: nil, rawChars: retained.count, finalChars: nil, modelName: nil,
                        disabledThinking: nil, usedAI: false, aiApplied: false, outcome: .failed
                    )
                    self.fallback(retained, message: self.activeAction == nil ? "识别收尾超时，已将听到的文字保留在 KoK 输入框，请核对" : "识别收尾超时，以下是部分转写，未插入。")
                }
                return
            }

            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty, self.voice.errorMessage != nil {
                // 不完整的听写不是最终稿：不整理、不插入、不写历史，保留给用户核对。
                self.recordMetric(
                    target: target, recordingStart: recordingStart, releaseAt: releaseAt,
                    sttStart: sttStart, sttEnd: sttEnd, llmLatency: nil, insertLatency: nil,
                    usage: nil, rawChars: cleaned.count, finalChars: nil, modelName: nil,
                    disabledThinking: nil, usedAI: false, aiApplied: false, outcome: .failed
                )
                self.fallback(cleaned, message: self.activeAction == nil ? "识别中断，已将部分文字保留在 KoK 输入框，请核对" : "识别中断，以下是部分转写，未插入。")
                return
            }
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
            var polishMetrics: VoicePolishMetrics?
            /// 整理没有产出可用稿时的原因；此时 finalText 一定还是原始转写。
            var polishFallback: VoiceRecoveryPolicy.PolishFallback?

            if let binding = self.activeAction {
                let config = self.engineManager.selectedChatEngine
                let started = ProcessInfo.processInfo.systemUptime
                if binding.plan.requiresModel {
                    self.model.phase = .polishing
                    usedAI = true
                    modelName = config?.modelName
                }
                do {
                    guard VoiceActionStore.shared.items.contains(binding) else { self.cancel(); return }
                    try binding.verify(backend: VoiceRecognitionSettings.backend, config: config)
                    finalText = try await VoiceActionRuntime().process(cleaned, plan: binding.plan, config: config)
                    guard !Task.isCancelled, self.finalizeTaskId == taskId else { return }
                    if binding.plan.requiresModel {
                        llmLatency = ProcessInfo.processInfo.systemUptime - started
                        aiApplied = true
                    }
                    guard VoiceActionStore.shared.items.contains(binding) else { self.cancel(); return }
                    try binding.verify(backend: VoiceRecognitionSettings.backend, config: self.engineManager.selectedChatEngine)
                    if binding.plan.delivery == .preview {
                        self.escapeMonitor.stop()
                        self.resetAfterPreview()
                        VoiceActionResultPanel.shared.present(finalText, title: binding.name)
                        return
                    }
                    if binding.plan.delivery == .copy {
                        guard !Task.isCancelled, self.finalizeTaskId == taskId else { return }
                        self.escapeMonitor.stop()
                        guard KOKClipboard.copy(finalText) else {
                            self.fallback(finalText, message: "复制失败，请在 KoK 中手动复制。")
                            return
                        }
                        self.resetAfterPreview()
                        StatusToast.shared.show(message: "已复制到剪贴板", systemImage: "doc.on.doc", tint: KOKColor.success)
                        return
                    }
                } catch {
                    guard !Task.isCancelled, self.finalizeTaskId == taskId else { return }
                    let undelivered = binding.plan.delivery == .copy ? "未复制" : "未插入"
                    self.fallback(cleaned, message: error.localizedDescription + " 以下为原始转写，\(undelivered)。")
                    return
                }
            } else if self.shouldPolish, let config = self.engineManager.voiceCleanupEngine {
                let disableThinking = self.cleanupDisableThinking
                self.model.phase = .polishing
                let context = VoicePolishContext(
                    level: VoicePolishLevel.current(),
                    appName: target?.localizedName,
                    bundleIdentifier: target?.bundleIdentifier,
                    terms: VoiceDictionaryStore.shared.dictationTerms(matching: cleaned),
                    appToneEnabled: self.appToneEnabled
                )
                let direct = VoicePolishRoute.isDirect(config: config)
                let polishStart = ProcessInfo.processInfo.systemUptime
                // 整理流程自己的超时依赖 Task 组取消；底层请求不按时退出时它不会按时返回。
                // 这里再套一层硬截止：到点直接拿原文继续，绝不无限停在「正在整理」。
                let result = await VoiceRecoveryPolicy.runWithDeadline(seconds: Self.polishTimeoutSeconds) {
                    await VoicePolishFlow.run(
                        raw: cleaned,
                        context: context,
                        config: config,
                        disableThinking: disableThinking,
                        timeout: Self.polishRequestBudgetSeconds
                    )
                }
                let polishLatency = ProcessInfo.processInfo.systemUptime - polishStart
                let outcome: VoicePolishOutcome?
                switch result {
                case .value(let value):
                    outcome = value
                case .expired, .cancelled:
                    outcome = nil
                }
                // 只有通过保真校验的整理稿才会替换原文；其余情况一律保留原始转写。
                let resolution = VoiceRecoveryPolicy.resolve(raw: cleaned, outcome: outcome)
                finalText = resolution.text
                let metrics = VoicePolishMetrics(
                    outcome: outcome, resolution: resolution, direct: direct, latency: polishLatency
                )
                polishMetrics = metrics
                usedAI = metrics.usedAI
                aiApplied = metrics.aiApplied
                llmLatency = metrics.llmLatency
                if usedAI {
                    usage = outcome?.usage
                    modelName = config.modelName
                    disabledThinking = disableThinking
                }
                polishFallback = resolution.fallback
                if let outcome, outcome.failure != nil || outcome.repairAttempted {
                    Diagnostics.log(
                        "voice-typing: polish level=\(context.level.rawValue) repairAttempted=\(outcome.repairAttempted) fallback=\(outcome.failure != nil)"
                    )
                }
                if let polishFallback {
                    Diagnostics.log("voice-typing: polish fallback reason=\(VoiceRecoveryPolicy.fallbackLabel(polishFallback))")
                }
            }

            let origin = await caret?.value
            guard !Task.isCancelled, self.finalizeTaskId == taskId else { return }
            self.caretTask = nil
            if let binding = self.activeAction {
                guard VoiceActionStore.shared.items.contains(binding) else { self.cancel(); return }
                do { try binding.verify(backend: VoiceRecognitionSettings.backend, config: self.engineManager.selectedChatEngine) }
                catch {
                    let action: String
                    switch binding.plan.delivery {
                    case .insert: action = "未插入"
                    case .preview: action = "未显示"
                    case .copy: action = "未复制"
                    }
                    self.fallback(finalText, message: "服务发生变化，结果\(action)，请重新核对动作。")
                    return
                }
            }
            if let practice {
                // Never paste into a new target after leaving the practice field.
                self.escapeMonitor.stop()
                if NSApp.isActive { VoicePractice.shared.deliver(finalText, to: practice) }
                self.resetAfterPreview()
                return
            }
            VoiceHistoryStore.shared.add(
                text: finalText,
                targetApp: target?.localizedName ?? ""
            )

            self.escapeMonitor.stop()
            self.model.phase = .inserting
            let insertStart = ProcessInfo.processInfo.systemUptime
            let result = await self.insert(finalText, into: target, origin: origin)
            let insertedAt = ProcessInfo.processInfo.systemUptime
            let insertLatency = insertedAt - insertStart
            let finishLatency = insertedAt - releaseAt

            // 使用数据只记「插进去了 / 没插进去」和耗时，不记任何文字。
            switch result {
            case .inserted:
                UsageMetricsStore.shared.record(
                    .dictationInserted,
                    duration: finishLatency,
                    app: target
                )
            case .noTarget, .needsAccessibility, .secureInput:
                UsageMetricsStore.shared.record(
                    .dictationFallback,
                    duration: finishLatency,
                    app: target
                )
            }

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
                fallbackMessage = "未能写回原位置，听写已留在 KoK，可手动复制"
                needsAccessibility = false
            case .needsAccessibility:
                outcome = .fallbackAccessibility
                fallbackMessage = self.activeAction == nil ? "需要辅助功能权限才能插入文字，文字已放进输入框" : "缺少辅助功能权限，结果未插入。"
                needsAccessibility = true
            case .secureInput:
                outcome = .fallbackSecureInput
                fallbackMessage = self.activeAction == nil ? "当前 App 开启了安全输入，无法模拟粘贴；文字已放进输入框" : "当前应用已开启安全输入，结果未插入。"
                needsAccessibility = false
            }

            SessionDiagnostics.shared.recordVoice(outcome, seconds: finishLatency)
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
                outcome: outcome,
                polish: polishMetrics,
                totalLatency: finishLatency
            )

            switch result {
            case .inserted:
                self.model.phase = .done
                self.hud.hide(after: 1.0)
                self.scheduleReset(after: 1.25)
                if let notice = VoiceRecoveryPolicy.fallbackNotice(polishFallback) {
                    // 整理没完成时插入的是原始转写：明确告诉用户该核对，
                    // 不能让它看起来像整理成功。沿用状态栏轻提示（与截图等后台流程相同），
                    // 不打开 KoK 面板，也不触发任何写回。
                    StatusToast.shared.show(
                        message: notice,
                        systemImage: "text.cursor",
                        tint: KOKColor.warning,
                        duration: 2.6
                    )
                }
            case .noTarget, .needsAccessibility, .secureInput:
                let reason = fallbackMessage ?? "文字已放进输入框"
                self.fallback(
                    finalText,
                    message: polishFallback == nil ? reason : "\(reason)。保留的是原始转写，请核对。",
                    needsAccessibility: needsAccessibility
                )
            }
        }
    }

    private func recordMetric(
        target: NSRunningApplication?,
        recordingStart: TimeInterval?,
        releaseAt: TimeInterval,
        sttStart: TimeInterval,
        sttEnd: TimeInterval,
        llmLatency: TimeInterval?,
        insertLatency: TimeInterval?,
        usage: LLMUsage?,
        rawChars: Int?,
        finalChars: Int?,
        modelName: String?,
        disabledThinking: Bool?,
        usedAI: Bool,
        aiApplied: Bool,
        outcome: VoiceDictationOutcome,
        polish: VoicePolishMetrics? = nil,
        totalLatency: TimeInterval? = nil
    ) {
        let elapsed = totalLatency ?? (sttEnd - releaseAt)
        if outcome == .failed || outcome == .emptyTranscript {
            SessionDiagnostics.shared.recordVoice(outcome, seconds: elapsed)
        }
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
            speechDuration: recordingStart.map { max(0, releaseAt - $0) },
            sttLatency: sttEnd - sttStart,
            llmLatency: llmLatency,
            insertLatency: insertLatency,
            totalLatency: elapsed,
            outcome: outcome,
            usedAI: usedAI,
            aiApplied: aiApplied,
            disabledThinking: disabledThinking,
            hudRequestLatency: hudRequestLatency,
            recorderReadyLatency: recorderReadyLatency,
            finishFeedbackLatency: finishFeedbackLatency,
            polishLatency: polish?.latency,
            polishRoute: polish?.route,
            polishStatus: polish?.status,
            polishRepairAttempted: polish?.repairAttempted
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
        into target: NSRunningApplication?,
        origin: DictationFocus?
    ) async -> InsertResult {
        guard Permissions.accessibilityTrusted else { return .needsAccessibility }
        guard !IsSecureEventInputEnabled() else { return .secureInput }
        guard let origin, origin.pid == target?.processIdentifier else { return .noTarget }
        if activeAction != nil, origin.editor == nil || origin.range == nil { return .noTarget }
        let counts = initialInputCounts
        let binding = activeAction
        var environment = WriteBack.Environment.targetAlreadyFocused
        environment.hasInsertionPoint = { pid in
            if let binding {
                guard VoiceActionStore.shared.items.contains(binding),
                      (try? binding.verify(backend: VoiceRecognitionSettings.backend, config: EngineManager.shared.selectedChatEngine)) != nil
                else { return false }
            }
            let now = DictationFocus.read(pid: pid)
            let allowed = origin.permits(now, inputUnchanged: counts == Self.inputCounts())
            Diagnostics.log("voice-typing: focus range=\(origin.range != nil) editor=\(origin.editor != nil) blocked=\(origin.blocked || now.blocked) allowed=\(allowed)")
            return allowed
        }
        // 与翻译卡「替换原处」、问答「插入光标」共用同一条写回路径：
        // 目标不在前台就不粘、剪贴板用完还回去、失败如实返回。
        // 说话落字时 KoK 从不抢焦点，目标一直都在前台，所以不需要等它准备好。
        switch await WriteBack.write(
            text,
            into: target,
            mode: .insertAtCaret,
            environment: environment
        ) {
        case .written:
            return .inserted
        case .noTarget, .notActivated:
            return .noTarget
        case .needsAccessibility:
            return .needsAccessibility
        case .secureInput:
            return .secureInput
        }
    }

    // MARK: - 失败与收尾

    private func resetAfterPreview() {
        hud.hide()
        model.phase = .done
        scheduleReset(after: 0.2)
    }

    private func fail(_ message: String) {
        cancelPreparingHUDTask()
        model.phase = .failed
        model.message = message
        model.finishHint = "按 \(triggerName) 重试"
        stopMaxDurationTimer()
        escapeMonitor.stop()
        if VoiceQuotaRecovery.isExhausted(message) {
            hud.hide()
            StatusToast.shared.show(
                message: "内置语音额度已用完",
                systemImage: "mic.slash.fill", tint: KOKColor.warning,
                actions: [
                    .init(title: "使用系统识别") { VoiceQuotaRecovery.useSystem() },
                    .init(title: "查看额度") { ChatPanelController.shared.onOpenSettings?(.models) }
                ]
            )
        } else {
            if !hud.isVisible { hud.show() }
            hud.hide(after: 1.8)
        }
        scheduleReset(after: 2.0)
    }

    private func failPermission() {
        model.phase = .failed
        model.message = VoiceInputService.requiresSpeechPermission
            ? "没有麦克风或语音识别权限"
            : "没有麦克风权限"
        model.finishHint = "授权后按 \(triggerName) 重试"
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
        voice.cancel()
        activeAction = nil
        model.phase = .idle
        model.targetAppName = ""
        model.finishHint = ""
        targetApp = nil
        practiceID = nil
        caretTask?.cancel()
        caretTask = nil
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
        practiceID = nil
        caretTask?.cancel()
        caretTask = nil
        recordingStartedAt = nil
        activeAction = nil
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
        if let practiceID {
            if NSApp.isActive { VoicePractice.shared.deliver(text, to: practiceID) }
            fail("练习中断，请核对部分转写")
            return
        }
        model.phase = .failed
        model.message = message
        model.finishHint = "请在 KoK 中核对文字"
        escapeMonitor.stop()
        hud.hide(after: 1.0)
        if activeAction != nil {
            VoiceActionResultPanel.shared.present(text, title: message, needsAccessibility: needsAccessibility)
            scheduleReset(after: 1.5)
            return
        }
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
        resetTask?.cancel()
        resetTask = nil
        cancelPreparingHUDTask()
        stopMaxDurationTimer()
        activeAction = nil
        model.phase = .idle
        model.message = ""
        model.targetAppName = ""
        model.finishHint = ""
        targetApp = nil
        practiceID = nil
        caretTask?.cancel()
        caretTask = nil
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
            self.showHUD()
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
            if self.activeAction != nil {
                self.cancel()
                StatusToast.shared.show(message: "录音已达时限，语音动作已取消", systemImage: "mic.slash", tint: KOKColor.warning)
                return
            }
            self.isPressed = false
            self.finish()
        }
    }

    private func stopMaxDurationTimer() {
        maxDurationTask?.cancel()
        maxDurationTask = nil
    }
}
