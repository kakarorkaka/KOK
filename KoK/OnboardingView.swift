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
    
    private func shortcut(for action: HotKeyAction) -> String {
        HotKeyManager.shared.shortcut(for: action)?.displayString ?? "未设置"
    }
    
    /// 还没有任何可用模型：这是第一次使用真正卡住的地方
    private var needsEngine: Bool { engineManager.engines.isEmpty }
    
    private var missingPermissions: [String] {
        var missing: [String] = []
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) {
            missing.append("辅助功能")
        }
        if VoiceInputService.needsPermission {
            missing.append("麦克风与语音")
        }
        // 屏幕录制只有 ⌥C 截图用，漏了它会显示「权限齐全」但一按 ⌥C 就失败
        if !Permissions.screenRecordingGranted {
            missing.append("屏幕录制（截图用，可稍后）")
        }
        return missing
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "character.book.closed.fill")
                    .foregroundColor(.blue)
                Text("欢迎使用 KoK")
                    .font(.headline)
            }
            
            if needsEngine {
                // 最重要的一步：没有服务商，App 什么都做不了。
                // 按钮直接落到设置 ▸ 引擎，而不是让人自己去状态栏右键菜单里找。
                VStack(alignment: .leading, spacing: 6) {
                    Label("还差一步：添加一个模型服务商", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundColor(.orange)
                    Text("填一把 API Key，勾选要用的模型，就能开始翻译。")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Button("去添加服务商") { onOpenSettings(.engine) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08))
                .cornerRadius(8)
            }
            
            VStack(alignment: .leading, spacing: 6) {
                shortcutRow(shortcut(for: .translate), "翻译选中文字")
                shortcutRow(shortcut(for: .chat), "点按提问，按住说话")
                shortcutRow(shortcut(for: .voiceTyping), "按住说话，整理后插入光标")
            }
            .padding(10)
            .background(Color.primary.opacity(0.04))
            .cornerRadius(8)
            
            Text("译文出来后可 ⌘↩ 替换回原处；选中文字后按住说话，问的也是这段内容。语音输入不需要选区，会直接落进当前光标；Fn 默认点按开始、再点结束（可在设置里改）。")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            
            if missingPermissions.isEmpty {
                Label("权限齐全", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundColor(.green)
            } else {
                Label("还差权限：\(missingPermissions.joined(separator: "、"))",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
            
            HStack {
                Button("打开设置") { onOpenSettings(needsEngine ? .engine : .general) }
                Spacer()
                Button("知道了") { onDismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
    
    private func shortcutRow(_ key: String, _ description: String) -> some View {
        HStack {
            Text(key)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(.blue)
                .frame(width: 48, alignment: .leading)
            Text(description)
                .font(.system(size: 12))
        }
    }
}
