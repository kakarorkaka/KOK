import SwiftUI

/// 示例由面板预填，只有用户确认发送才会发起请求。
struct OnboardingView: View {
    let onOpenSettings: (SettingsTab) -> Void
    let onDismiss: () -> Void
    var onTrySample: (() -> Void)? = nil

    @ObservedObject private var engines = EngineManager.shared
    @ObservedObject private var hotKeys = HotKeyManager.shared
    @State private var alternative: HotKeyManager.Shortcut?

    private var conflict: Bool { hotKeys.conflictedActions.contains(.translate) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                KOKBrandMark(size: 36).accessibilityHidden(true)
                Text("试着翻译一句话")
                    .font(KOKType.title)
                    .accessibilityAddTraits(.isHeader)
            }
            if engines.engines.isEmpty {
                Text("请先添加一个翻译服务。")
            } else {
                Text("打开示例后，按回车键发送给当前服务。试用示例无需授权。")
                Divider()
                shortcutHint
            }
            HStack(spacing: 10) {
                Button("以后再说") { finish(onDismiss) }
                    .buttonStyle(KOKSubtleButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if engines.engines.isEmpty {
                    Button("添加服务") { finish { onOpenSettings(.models) } }
                        .buttonStyle(KOKPrimaryButtonStyle())
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("打开示例") { finish(onTrySample ?? onDismiss) }
                        .buttonStyle(KOKPrimaryButtonStyle())
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .font(KOKType.label)
        .foregroundStyle(KOKColor.ink)
        .fixedSize(horizontal: false, vertical: true)
        .padding(22)
        .frame(width: 360)
        .background(KOKColor.surface)
        .tint(KOKAccent.base)
        .onChange(of: conflict, initial: true) { _, blocked in
            alternative = blocked ? hotKeys.suggestedAlternative(for: .translate) : nil
        }
    }

    @ViewBuilder private var shortcutHint: some View {
        if let shortcut = hotKeys.shortcut(for: .translate), !conflict {
            HStack {
                Text("在其他应用中选中文字后按")
                KOKShortcutKeys(shortcut: shortcut.displayString)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("在其他应用中选中文字后按 \(shortcut.displayString) 翻译")
            Text("读取选中文字需要「辅助功能」权限。")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.inkSecondary)
        } else {
            Text(conflict ? "翻译快捷键已被占用。" : "还没有设置翻译快捷键。")
            if conflict, let alternative {
                Button("换成 \(alternative.displayString)") {
                    hotKeys.applySuggestedAlternative(for: .translate)
                }
                .buttonStyle(KOKLinkButtonStyle())
            } else {
                Button("设置快捷键") { onOpenSettings(.general) }
                    .buttonStyle(KOKLinkButtonStyle())
            }
        }
    }

    private func finish(_ action: () -> Void) {
        UsageMetricsStore.shared.record(.onboardingCompleted)
        action()
    }
}
