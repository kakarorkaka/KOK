//
//  SettingsComponents.swift
//  KoK
//
//  设置窗口共用的版式与控件。
//  设置子页走「固定页头 + 圆角卡片 + 分组行」，个人页复用卡片、输入与按钮的语言。
//  系统语义（TextField / Toggle / Picker / 按钮）保留，只统一外观与节奏。
//

import SwiftUI

// MARK: - 尺寸

enum KOKSettings {
    static let pagePadding: CGFloat = 28
    static let contentMaxWidth: CGFloat = 820
    /// 低频的服务商管理页需要两列；它比普通设置列宽，避免列表和详情互相挤。
    static let managerContentMaxWidth: CGFloat = 900
    static let sidebarWidth: CGFloat = 184
    static let rowPaddingH: CGFloat = 14
    static let rowPaddingV: CGFloat = 11
    static let firstGroupInset: CGFloat = 16
    static let sectionHeaderTopPadding: CGFloat = 22
    static let sheetSectionHeaderTopPadding: CGFloat = 16
    static let fieldLabelWidth: CGFloat = 104
}

enum KOKSettingsWindow {
    static let defaultWidth: CGFloat = 1080
    static let defaultHeight: CGFloat = 720
    static let minWidth: CGFloat = 960
    static let minHeight: CGFloat = 590
    /// 全尺寸内容窗口上给红绿灯和标题栏预留的高度。
    static let chromeTopInset: CGFloat = 32
}

// MARK: - 页头

/// 五个设置页使用相同的固定标题，说明只保留在相关操作旁。
struct SettingsPage<Content: View>: View {
    let title: String
    private let subtitle: String?
    private let content: Content
    private let scrollTarget: Binding<String?>?
    @State private var isConsumingScroll = false

    init(
        _ title: String,
        subtitle: String? = nil,
        scrollTarget: Binding<String?>? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.scrollTarget = scrollTarget
        self.content = content()
    }

    var body: some View {
        GeometryReader { geometry in
            // 以完整页面计算列宽，避免常驻滚动条让正文相对固定页头横移。
            let inset = KOKSettings.pagePadding + max(0, geometry.size.width - KOKSettings.contentMaxWidth) / 2
            let width = max(0, geometry.size.width - 2 * inset)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(KOKType.pageTitle)
                        .foregroundStyle(KOKColor.ink)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle).font(KOKType.control).foregroundStyle(KOKColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, inset + 2)
                .padding(.top, 18)
                .padding(.bottom, 6)

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            content
                        }
                        .frame(width: width, alignment: .leading)
                        .padding(.leading, inset)
                        .padding(.bottom, 30)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onAppear { consumeScrollTarget(proxy) }
                    .onChange(of: scrollTarget?.wrappedValue) { _, _ in
                        consumeScrollTarget(proxy)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.clear)
        .environment(\.kokSettingsFlat, false)
    }

    /// 深链接只在页面出现后滚一次。等切页淡入与内容布局完成再滚，
    /// 消费后清空，避免下次进入还停在旧位置。
    private func consumeScrollTarget(_ proxy: ScrollViewProxy) {
        guard !isConsumingScroll,
              let binding = scrollTarget,
              let id = binding.wrappedValue,
              !id.isEmpty else { return }
        isConsumingScroll = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            proxy.scrollTo(id, anchor: .top)
            if binding.wrappedValue == id {
                binding.wrappedValue = nil
            }
            isConsumingScroll = false
        }
    }
}

// MARK: - 分组与卡片

struct SettingsSectionHeader: View {
    let title: String
    var hint: String? = nil
    var actionTitle: String? = nil
    var actionIsDestructive = false
    var actionDisabled = false
    var action: (() -> Void)? = nil
    @Environment(\.kokSettingsFlat) private var flat

    init(
        _ title: String,
        hint: String? = nil,
        actionTitle: String? = nil,
        actionIsDestructive: Bool = false,
        actionDisabled: Bool = false,
        action: (() -> Void)? = nil
    ) {
        self.title = title
        self.hint = hint
        self.actionTitle = actionTitle
        self.actionIsDestructive = actionIsDestructive
        self.actionDisabled = actionDisabled
        self.action = action
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(KOKType.label.weight(.semibold))
                .foregroundStyle(KOKColor.inkSecondary)
                // 分组标题：让读屏能按标题跳读，而不是当成一串普通文字。
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 8)

            if let hint {
                Text(hint)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkMuted)
            }

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(
                        KOKLinkButtonStyle(
                            color: actionIsDestructive ? KOKColor.danger : KOKAccent.strong
                        )
                    )
                    .disabled(actionDisabled)
                    .opacity(actionDisabled ? 0.45 : 1)
            }
        }
        .padding(.horizontal, flat ? KOKSettings.rowPaddingH : 2)
        .padding(.top, flat ? KOKSettings.sectionHeaderTopPadding : KOKSettings.sheetSectionHeaderTopPadding)
        .padding(.bottom, flat ? 8 : 7)
    }
}

struct SettingsCard<Content: View>: View {
    private let content: Content
    @Environment(\.kokSettingsFlat) private var flat

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            flat ? Color.clear : KOKColor.surface,
            in: RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
                .stroke(flat ? Color.clear : KOKColor.hairline, lineWidth: 1)
        )
        .shadow(color: flat ? Color.clear : KOKColor.cardShadow, radius: 2, y: 1)
    }
}

private struct KOKSettingsCardModifier: ViewModifier {
    @Environment(\.kokSettingsFlat) private var flat

    func body(content: Content) -> some View {
        content
            .background(
                flat ? Color.clear : KOKColor.surface,
                in: RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: KOKRadius.card, style: .continuous)
                    .stroke(flat ? Color.clear : KOKColor.hairline, lineWidth: 1)
            )
            .shadow(color: flat ? Color.clear : KOKColor.cardShadow, radius: 2, y: 1)
    }
}

extension View {
    func settingsCard() -> some View {
        modifier(KOKSettingsCardModifier())
    }
}

struct SettingsRowDivider: View {
    @Environment(\.kokSettingsFlat) private var flat

    var body: some View {
        Rectangle()
            .fill(KOKColor.hairline)
            .frame(height: 1)
            .padding(.leading, KOKSettings.rowPaddingH)
            .padding(.trailing, flat ? KOKSettings.rowPaddingH : 0)
    }
}

/// 分组说明，四页统一用同一种字重、颜色与行距。
struct SettingsNote: View {
    let text: String
    @Environment(\.kokSettingsFlat) private var flat

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(KOKType.caption)
            .foregroundStyle(KOKColor.inkMuted)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, flat ? KOKSettings.rowPaddingH : 2)
            .padding(.top, 7)
    }
}

// MARK: - 行

struct SettingsRow<Trailing: View>: View {
    let title: String
    var subtitle: String?
    private let trailing: Trailing
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(KOKType.settingsLabel)
                    .foregroundStyle(isEnabled ? KOKColor.ink : KOKColor.inkMuted)
                if let subtitle {
                    Text(subtitle)
                        .font(KOKType.caption)
                        .foregroundStyle(isEnabled ? KOKColor.inkSecondary : KOKColor.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, KOKSettings.rowPaddingH)
        .padding(.vertical, KOKSettings.rowPaddingV)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 无标题的自由行，用来放输入框、操作按钮或说明。
struct SettingsRawRow<Content: View>: View {
    private let content: Content
    private let verticalPadding: CGFloat

    init(verticalPadding: CGFloat = KOKSettings.rowPaddingV, @ViewBuilder content: () -> Content) {
        self.verticalPadding = verticalPadding
        self.content = content()
    }

    var body: some View {
        content
            .padding(.horizontal, KOKSettings.rowPaddingH)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    init(_ title: String, subtitle: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
    }

    var body: some View {
        SettingsRow(title, subtitle: subtitle) {
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(title)
        }
    }
}

/// 左侧固定标签宽度的输入行，保证同一张卡片里输入框左边缘对齐。
struct SettingsFieldRow<Content: View>: View {
    let title: String
    private let content: Content
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(KOKType.control)
                .foregroundStyle(isEnabled ? KOKColor.ink : KOKColor.inkMuted)
                .frame(width: KOKSettings.fieldLabelWidth, alignment: .leading)

            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, KOKSettings.rowPaddingH)
        .padding(.vertical, KOKSettings.rowPaddingV)
    }
}

struct SettingsPermissionRow: View {
    let title: String
    let granted: Bool
    var grantedText: String = "已授权"
    var actionTitle: String = "授权"
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(granted ? KOKColor.success : KOKColor.inkSecondary)
                .frame(width: 20)
                .contentTransition(.symbolEffect(.replace))

            Text(title)
                .font(KOKType.settingsLabel)
                .foregroundStyle(KOKColor.ink)

            Spacer(minLength: 8)

            if granted {
                Text(grantedText)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.success)
                    .contentTransition(.opacity)
            } else if let action {
                Button(actionTitle, action: action)
                    .buttonStyle(KOKSubtleButtonStyle())
            }
        }
        .padding(.horizontal, KOKSettings.rowPaddingH)
        .padding(.vertical, 6)
        .frame(minHeight: 38)
        .kokAnimation(KOKMotion.state, value: granted)
    }
}

/// 多选列表里的一行：复选框 + 名称 + 等宽 ID。
/// 用在「添加服务商」和「获取模型」弹窗里，两处保持同一套排版。
struct SettingsCheckRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(KOKColor.ink)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(detail)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(KOKColor.inkSecondary)
                    .lineLimit(1)
            }
        }
        .toggleStyle(.checkbox)
        .padding(.horizontal, KOKSettings.rowPaddingH)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 输入框

struct SettingsTextField: View {
    var placeholder: String = ""
    @Binding var text: String
    var isSecure = false
    var onSubmit: (() -> Void)? = nil

    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if isSecure {
                SecureField(placeholder, text: $text)
                    .focused($focused)
                    .onSubmit { onSubmit?() }
            } else {
                TextField(placeholder, text: $text)
                    .focused($focused)
                    .onSubmit { onSubmit?() }
            }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 12.5))
        .foregroundStyle(KOKColor.ink)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(
            KOKColor.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    // 焦点环必须一眼看得见：borderStrong 只有约 1.4:1，键盘用户等于没有焦点提示。
                    focused ? KOKAccent.strong : KOKColor.hairline,
                    lineWidth: focused ? 2 : 1
                )
        )
        .kokAnimation(KOKMotion.feedback, value: focused)
    }
}

struct SettingsTextEditor: View {
    @Binding var text: String
    var height: CGFloat = 140

    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(KOKColor.ink)
            .scrollContentBackground(.hidden)
            .padding(8)
            .frame(height: height)
            .background(
                KOKColor.surfaceSubtle,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        focused ? KOKAccent.strong : KOKColor.hairline,
                        lineWidth: focused ? 2 : 1
                    )
            )
            .focused($focused)
            .kokAnimation(KOKMotion.feedback, value: focused)
    }
}

// MARK: - 文字链接按钮

struct KOKLinkButtonStyle: ButtonStyle {
    static let horizontalInset: CGFloat = 5
    var color: Color = KOKAccent.strong

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, color: color)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        let color: Color
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(KOKType.label.weight(.semibold))
                .foregroundStyle(color.opacity(isEnabled ? (configuration.isPressed ? 0.62 : 1) : 0.45))
                .padding(.horizontal, KOKLinkButtonStyle.horizontalInset)
                .padding(.vertical, 3)
                .background(
                    hovering && isEnabled ? KOKColor.hoverFill : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onHover { hovering = isEnabled && $0 }
                .kokAnimation(KOKMotion.feedback, value: hovering)
                .kokAnimation(KOKMotion.feedback, value: configuration.isPressed)
        }
    }
}
