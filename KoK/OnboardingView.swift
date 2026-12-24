//
//  OnboardingView.swift
//  KoK
//
//  首次启动的引导卡片：列出现有的快捷键与缺失的权限。
//  快捷键显示的是**当前实际注册**的键，而不是写死的默认值。
//

import SwiftUI
import HotKey
import ApplicationServices

// MARK: - 首次启动引导

/// 只出现一次的引导卡片：列出现有的快捷键与缺失的权限。
/// 快捷键显示的是**当前实际注册**的键，而不是写死的默认值。
struct OnboardingView: View {
    let onOpenSettings: (SettingsTab) -> Void
    let onDismiss: () -> Void
    
    @ObservedObject private var engineManager = EngineManager.shared
    @ObservedObject private var voiceShortcuts = VoiceShortcutManager.shared
    @AppStorage("voice_typing_fn_mode") private var fnModeRaw = VoiceTypingController.FnMode.toggle.rawValue
    
    private func shortcut(for action: HotKeyAction) -> String {
        HotKeyManager.shared.shortcut(for: action)?.displayString ?? "未设置"
    }
    
    /// 还没有任何可用模型：这是第一次使用真正卡住的地方
    private var needsEngine: Bool { engineManager.engines.isEmpty }
    
    private var missingRequiredPermissions: [String] {
        var missing: [String] = []
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) {
            missing.append("辅助功能")
        }
        if VoiceInputService.needsPermission {
            missing.append("麦克风与语音")
        }
        return missing
    }

    private var fnMode: VoiceTypingController.FnMode {
        VoiceTypingController.FnMode(rawValue: fnModeRaw) ?? .toggle
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if needsEngine {
                engineCallout
                    .padding(.top, 14)
            }

            commandList
                .padding(.top, 14)

            permissionSummary
                .padding(.top, 12)

            actionRow
                .padding(.top, 14)
        }
        .padding(17)
        .frame(width: 380)
        .tint(KOKAccent.base)
    }

    private var header: some View {
        HStack(spacing: 11) {
            KOKBrandMark(size: 39)
            VStack(alignment: .leading, spacing: 4) {
                Text("欢迎使用 KoK")
                    .font(KOKType.title)
                    .foregroundStyle(KOKColor.ink)
                Text("翻译 · 提问 · 说话落字")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
            }
        }
    }

    private var engineCallout: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("还差一步：添加一个模型服务商", systemImage: "exclamationmark.triangle.fill")
                .font(KOKType.label.weight(.semibold))
                .foregroundStyle(KOKColor.warning)
            Text("填好 API Key，勾选要用的模型，就能开始翻译。")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KOKColor.warning.opacity(0.08),
            in: RoundedRectangle(cornerRadius: KOKRadius.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KOKRadius.control, style: .continuous)
                .stroke(KOKColor.warning.opacity(0.16), lineWidth: 1)
        )
    }

    private var commandList: some View {
        VStack(spacing: 0) {
            commandRow(
                index: 1,
                title: "选中文字即翻译",
                subtitle: "译文可一键替换回原处",
                shortcut: shortcut(for: .translate)
            )
            Divider()
            commandRow(
                index: 2,
                title: "提问或语音",
                subtitle: "点按提问，按住说话",
                shortcut: shortcut(for: .chat)
            )
            if voiceShortcuts.shortcut.isEnabled {
                Divider()
                commandRow(
                    index: 3,
                    title: "语音输入",
                    subtitle: fnMode == .hold
                        ? "按住说话，松开后落入当前光标"
                        : "点按开始，再按一次结束",
                    shortcut: voiceShortcuts.shortcut.displayString
                )
            }
        }
        .background(
            KOKColor.surface,
            in: RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
                .stroke(KOKColor.hairline, lineWidth: 1)
        )
    }

    private func commandRow(
        index: Int,
        title: String,
        subtitle: String,
        shortcut: String
    ) -> some View {
        HStack(spacing: 8) {
            Text(String(format: "%02d", index))
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(KOKColor.inkMuted)
                .frame(width: 16, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(KOKColor.ink)
                Text(subtitle)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
            }

            Spacer(minLength: 8)

            KOKShortcutKeys(shortcut: shortcut)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)，\(subtitle)，快捷键 \(shortcut)")
    }

    private var permissionSummary: some View {
        HStack(spacing: 8) {
            if missingRequiredPermissions.isEmpty {
                Label("所需权限齐全", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(KOKColor.success)
                Spacer(minLength: 0)
                if !Permissions.screenRecordingGranted {
                    Text("屏幕录制可稍后开启")
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.inkMuted)
                }
            } else {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(KOKColor.warning)
                Text("还差权限：\(missingRequiredPermissions.joined(separator: "、"))")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button("打开设置") { onOpenSettings(.general) }
                .buttonStyle(KOKSubtleButtonStyle())
            Spacer(minLength: 0)
            if needsEngine {
                Button("去添加服务商") { onOpenSettings(.engine) }
                    .buttonStyle(KOKPrimaryButtonStyle())
            } else {
                Button("开始使用") { onDismiss() }
                    .buttonStyle(KOKPrimaryButtonStyle())
            }
        }
    }
}
