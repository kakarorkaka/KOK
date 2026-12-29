//
//  Permissions.swift
//  KoK
//
//  系统权限的申请与跳转。
//
//  macOS 的规矩：系统授权框只弹一次，用户拒绝之后再调申请接口不会弹任何东西，
//  表现就是「去授权」点了没反应。所以必须按状态分流：
//  还没问过才申请，已经拒绝就直接跳系统设置里对应的面板。
//

import AppKit
import AVFoundation
import Speech
import ApplicationServices

/// 系统设置里的隐私面板
enum SystemSettingsPane: String {
    case accessibility = "Privacy_Accessibility"
    case microphone = "Privacy_Microphone"
    case speechRecognition = "Privacy_SpeechRecognition"
    case screenCapture = "Privacy_ScreenCapture"
    
    var url: URL? {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)")
    }
}

enum Permissions {
    
    // MARK: - 状态
    
    static var accessibilityTrusted: Bool { AXIsProcessTrusted() }
    
    static var microphoneStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    /// 麦克风是否已授权（调用方不必自己 import AVFoundation）
    static var microphoneGranted: Bool { microphoneStatus == .authorized }
    
    static var speechStatus: SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }
    
    static var screenRecordingGranted: Bool { CGPreflightScreenCaptureAccess() }
    
    /// 当前识别引擎需要的语音权限都拿到了。混元 ASR 只走麦克风。
    static var voiceGranted: Bool {
        microphoneStatus == .authorized
            && (!VoiceInputService.requiresSpeechPermission || speechStatus == .authorized)
    }

    /// 状态行只看当前识别引擎真正需要的权限（混元 ASR 不要求语音识别权限）。
    static var voicePermissionSatisfied: Bool {
        VoiceInputService.permissionGranted(
            microphone: microphoneStatus == .authorized,
            speech: speechStatus == .authorized
        )
    }
    
    // MARK: - 申请（不跳系统设置）
    
    /// 申请麦克风与语音识别。
    /// 只在「还没问过」时真正申请；已经拒绝的直接返回 false，不去碰系统设置——
    /// 语音流程是按着键触发的，不该在用户说话途中突然弹出系统设置窗口。
    static func requestVoice(includeSpeech: Bool = true) async -> (microphone: Bool, speech: Bool) {
        let microphone: Bool
        switch microphoneStatus {
        case .authorized: microphone = true
        case .notDetermined: microphone = await AVCaptureDevice.requestAccess(for: .audio)
        default: microphone = false
        }
        
        guard microphone else { return (false, !includeSpeech || speechStatus == .authorized) }
        let speech: Bool
        if !includeSpeech {
            speech = true
        } else {
            switch speechStatus {
            case .authorized: speech = true
            case .notDetermined:
                speech = await withCheckedContinuation { continuation in
                    SFSpeechRecognizer.requestAuthorization { status in
                        continuation.resume(returning: status == .authorized)
                    }
                }
            default: speech = false
            }
        }
        
        return (microphone, speech)
    }

    /// 只申请语音识别；文件转写不需要麦克风。
    static func requestSpeech() async -> Bool {
        switch speechStatus {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }
    
    // MARK: - 「去授权」：按状态分流
    
    /// 辅助功能：先弹系统框；弹过仍没授权就跳系统设置面板
    static func grantAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) {
            open(.accessibility)
        }
    }
    
    /// 语音「去授权」该跳哪个面板（nil = 还没问过，走申请）。
    /// 抽成纯函数是为了能测——测试不能真的去申请权限。
    static func voiceGrantTarget(
        microphone: AVAuthorizationStatus,
        speech: SFSpeechRecognizerAuthorizationStatus,
        needsSpeech: Bool = true
    ) -> SystemSettingsPane? {
        if microphone == .denied || microphone == .restricted { return .microphone }
        if needsSpeech, microphone == .authorized, speech == .denied || speech == .restricted { return .speechRecognition }
        return nil
    }
    
    static var voiceSettingsRequired: Bool {
        voiceGrantTarget(microphone: microphoneStatus, speech: speechStatus,
                         needsSpeech: VoiceInputService.requiresSpeechPermission) != nil
    }

    /// 麦克风与语音识别：还没问过才申请；已经拒绝就直接跳对应的面板
    static func grantVoice() async {
        let needsSpeech = VoiceInputService.requiresSpeechPermission
        if let pane = voiceGrantTarget(microphone: microphoneStatus, speech: speechStatus, needsSpeech: needsSpeech) {
            open(pane)
            return
        }
        _ = await requestVoice(includeSpeech: needsSpeech)
    }
    
    /// 屏幕录制：申请一次；没拿到就跳面板（被拒之后系统不会再弹框）
    static func grantScreenRecording() {
        if !CGRequestScreenCaptureAccess() {
            open(.screenCapture)
        }
    }
    
    // MARK: - 跳转
    
    static func open(_ pane: SystemSettingsPane) {
        guard let url = pane.url else { return }
        NSWorkspace.shared.open(url)
    }
}

/// 屏幕录制授权要在新进程里才生效：给出一个明确的「重新打开」动作，
/// 不要求用户自己猜怎么退出、再去启动台开一次。
@MainActor
enum AppRelauncher {
    static func relaunch() {
        let bundlePath = Bundle.main.bundlePath
        guard FileManager.default.fileExists(atPath: bundlePath),
              !bundlePath.contains("'") else {
            Diagnostics.log("relaunch: bundle path unavailable or contains quote")
            return
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.5; /usr/bin/open -n '\(bundlePath)'"]
        do {
            try task.run()
        } catch {
            Diagnostics.log("relaunch: failed \(error.localizedDescription)")
            return
        }
        NSApp.terminate(nil)
    }
}
