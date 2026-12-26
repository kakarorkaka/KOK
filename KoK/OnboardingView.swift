//
//  OnboardingView.swift
//  KoK
//
//  首次启动的引导卡片：四步走完「能用了」。
//
//  1. 权限：缺哪项给哪项的入口，全部就绪才让下一步；
//  2. 快捷键：显示**当前实际注册**的键，而不是写死的默认值；
//  3. 试一次：打开面板预填一句示例，用户自己按发送，第一次成功翻译就在这里发生；
//  4. 完成：可以开始用了。
//
//  每一步都能退回上一步；「试一次」可以跳过——不想被打扰的用户不会被卡住。
//

import SwiftUI
import HotKey
import ApplicationServices

// MARK: - 首次启动引导

struct OnboardingView: View {
    let onOpenSettings: (SettingsTab) -> Void
    let onDismiss: () -> Void
    /// 「打开面板试一次」：由 AppDelegate 注入，测试 target 不含 KoKApp.swift。
    var onTrySample: (() -> Void)? = nil

    @ObservedObject private var engineManager = EngineManager.shared
    @ObservedObject private var voiceShortcuts = VoiceShortcutManager.shared
    @AppStorage("voice_typing_fn_mode") private var fnModeRaw = VoiceTypingController.FnMode.toggle.rawValue

    @State private var step: Step = .permissions
    @State private var permissionTick = 0

    private enum Step: Int, CaseIterable {
        case permissions, shortcuts, tryIt, done

        var title: String {
            switch self {
            case .permissions: return "先给权限"
            case .shortcuts: return "记住快捷键"
            case .tryIt: return "试一次"
            case .done: return "可以开始用了"
            }
        }
    }

    private func shortcut(for action: HotKeyAction) -> String {
        HotKeyManager.shared.shortcut(for: action)?.displayString ?? "未设置"
    }

    /// 还没有任何可用模型：这是第一次使用真正卡住的地方
    private var needsEngine: Bool { engineManager.engines.isEmpty }

    private var accessibilityGranted: Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    private var voiceGranted: Bool { !VoiceInputService.needsPermission }

    private var missingRequiredPermissions: [String] {
        var missing: [String] = []
        if !accessibilityGranted { missing.append("辅助功能") }
        if !voiceGranted { missing.append("麦克风与语音") }
        return missing
    }

    private var fnMode: VoiceTypingController.FnMode {
        VoiceTypingController.FnMode(rawValue: fnModeRaw) ?? .toggle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            progress
                .padding(.top, 12)

            if needsEngine {
                engineCallout
                    .padding(.top, 12)
            }

            stepContent
                .padding(.top, 14)

            actionRow
                .padding(.top, 16)
        }
        .padding(17)
        .frame(width: 380)
        // 卡片自己带纸面底，不跟随系统 popover 材质。
        .background(KOKColor.surface)
        .tint(KOKAccent.base)
        // 用户可能刚在系统设置里授权完切回来：回到前台时重新读一次权限状态。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissionTick += 1
        }
    }

    // MARK: - 头部与进度

    private var header: some View {
        HStack(spacing: 11) {
            KOKBrandMark(size: 39)
            VStack(alignment: .leading, spacing: 4) {
                Text("欢迎使用 KoK")
                    .font(KOKType.title)
                    .foregroundStyle(KOKColor.ink)
                Text(step.title)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
        }
    }

    private var progress: some View {
        HStack(spacing: 5) {
            ForEach(Step.allCases, id: \.rawValue) { item in
                Capsule()
                    .fill(item.rawValue <= step.rawValue ? KOKColor.ink.opacity(0.75) : KOKColor.hairline)
                    .frame(height: 3)
                    .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(step.rawValue + 1) 步，共 \(Step.allCases.count) 步：\(step.title)")
    }

    // MARK: - 每一步的内容

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .permissions:
            permissionList
        case .shortcuts:
            commandList
        case .tryIt:
            tryItCard
        case .done:
            doneCard
        }
    }

    private var permissionList: some View {
        VStack(spacing: 0) {
            permissionRow(
                title: "辅助功能",
                subtitle: "读取选中的文字、注册全局快捷键",
                granted: accessibilityGranted
            ) {
                onOpenSettings(.permissions)
            }
            Divider()
            permissionRow(
                title: "麦克风与语音",
                subtitle: "语音提问和说话落字",
                granted: voiceGranted
            ) {
                onOpenSettings(.permissions)
            }
            Divider()
            permissionRow(
                title: "屏幕录制",
                subtitle: "截图与长截图，可稍后开启",
                granted: Permissions.screenRecordingGranted,
                isOptional: true
            ) {
                onOpenSettings(.permissions)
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
        .id(permissionTick)
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        isOptional: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : (isOptional ? "circle.dashed" : "exclamationmark.triangle.fill"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(granted ? KOKColor.success : (isOptional ? KOKColor.inkMuted : KOKColor.warning))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(KOKColor.ink)
                Text(subtitle)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
            }

            Spacer(minLength: 8)

            if granted {
                Text("已就绪")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkMuted)
            } else {
                Button(isOptional ? "去开启" : "去授权") { action() }
                    .buttonStyle(KOKSubtleButtonStyle())
                    .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)，\(granted ? "已就绪" : "未授权")")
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

    private var tryItCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("打开面板，里面已经放好一句示例。")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(KOKColor.ink)
            Text("按 ↩ 发送，看到译文就算装好了。也可以跳过，之后随时用快捷键。")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KOKColor.surface,
            in: RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
                .stroke(KOKColor.hairline, lineWidth: 1)
        )
    }

    private var doneCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("所需权限齐全", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(KOKColor.success)
            Text("随时可以在状态栏图标上点右键，打开设置、提问或截图。")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KOKColor.surface,
            in: RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
                .stroke(KOKColor.hairline, lineWidth: 1)
        )
    }

    // MARK: - 操作行

    private var actionRow: some View {
        HStack(spacing: 8) {
            if step != .permissions {
                Button("上一步") { goBack() }
                    .buttonStyle(KOKSubtleButtonStyle())
            } else {
                Button("打开设置") { onOpenSettings(.permissions) }
                    .buttonStyle(KOKSubtleButtonStyle())
            }

            Spacer(minLength: 0)

            switch step {
            case .permissions:
                Button(missingRequiredPermissions.isEmpty ? "下一步" : "先跳过") { advance() }
                    .buttonStyle(KOKPrimaryButtonStyle())
            case .shortcuts:
                Button("下一步") { advance() }
                    .buttonStyle(KOKPrimaryButtonStyle())
            case .tryIt:
                Button("打开面板试一次") {
                    onTrySample?()
                    advance()
                }
                .buttonStyle(KOKPrimaryButtonStyle())
                Button("跳过") { advance() }
                    .buttonStyle(KOKSubtleButtonStyle())
            case .done:
                if needsEngine {
                    Button("去添加服务商") { onOpenSettings(.models) }
                        .buttonStyle(KOKPrimaryButtonStyle())
                } else {
                    Button("开始使用") { onDismiss() }
                        .buttonStyle(KOKPrimaryButtonStyle())
                }
            }
        }
    }

    private func advance() {
        guard let next = Step(rawValue: step.rawValue + 1) else { return }
        step = next
    }

    private func goBack() {
        guard let previous = Step(rawValue: step.rawValue - 1) else { return }
        step = previous
    }
}
