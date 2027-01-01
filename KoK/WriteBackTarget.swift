import AppKit
import ApplicationServices
import Carbon

/// Fn 不激活窗口。部分 Web 编辑器只暴露窗口或容器，不提供文本范围。
/// 只比较系统提供的焦点信息，不读取正文；未知位置不能当成第 0 个字符。
nonisolated struct DictationFocus: @unchecked Sendable {
    let pid: pid_t
    var window: AXUIElement?
    var editor: AXUIElement?
    var range: NSRange?
    var blocked = false

    func permits(_ now: Self, inputUnchanged: Bool) -> Bool {
        guard !blocked, !now.blocked, pid == now.pid, inputUnchanged,
              range == now.range, (range?.length ?? 0) == 0 else { return false }
        func same(_ a: AXUIElement?, _ b: AXUIElement?) -> Bool {
            if let a, let b { return CFEqual(a, b) }
            return a == nil && b == nil
        }
        return same(window, now.window) && same(editor, now.editor)
    }

    static func read(pid: pid_t) -> Self {
        var result = Self(pid: pid)
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(), pid != ProcessInfo.processInfo.processIdentifier
        else { return Self(pid: pid, blocked: true) }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
            return value
        }
        func element(_ key: String) -> AXUIElement? {
            guard let value = attribute(app, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }
        result.window = element(kAXFocusedWindowAttribute)
        result.editor = element(kAXFocusedUIElementAttribute)
        guard let editor = result.editor else { return result }
        AXUIElementSetMessagingTimeout(editor, 0.1)
        var owner: pid_t = 0
        guard AXUIElementGetPid(editor, &owner) == .success, owner == pid,
              attribute(editor, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              attribute(editor, kAXEnabledAttribute) as? Bool != false,
              attribute(editor, "AXEditable") as? Bool != false else {
            result.blocked = true
            return result
        }
        var value = attribute(editor, kAXSelectedTextRangeAttribute)
        if let ranges = attribute(editor, kAXSelectedTextRangesAttribute) as? [AnyObject], !ranges.isEmpty {
            if ranges.count > 1 || value.map({ !CFEqual($0, ranges[0]) }) == true { result.blocked = true }
            value = ranges[0]
        }
        if let value {
            var range = CFRange()
            guard CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cfRange, &range),
                  range.location >= 0, range.location != NSNotFound, range.length == 0 else {
                result.blocked = true
                return result
            }
            result.range = NSRange(location: range.location, length: 0)
        }
        return result
    }
}

/// 写回凭据只在本轮存在，既不进历史记录，也不参与模型请求。
/// 同一个应用可能有多个窗口或输入框；PID 不能代替控件与选区。
struct WriteBackTarget: Equatable {
    let app: NSRunningApplication
    private let editor: AXUIElement?
    private let range: NSRange
    private let selection: String?

    var isCaret: Bool { range.length == 0 && range.location != NSNotFound }

    /// 浏览器会把选中的内嵌图片报告成 U+FFFC。只有占位符时应继续取图，正文混排则保留原文。
    static func hasSelectionText(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value != 0xFFFC && !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    /// 仅用于上一次粘贴尚待归还剪贴板时。只读已有 AX 选区，不触碰整个输入框。
    var selectedText: String? {
        guard !isCaret, let text = selection?.trimmingCharacters(in: .whitespacesAndNewlines),
              Self.hasSelectionText(text), text.count <= SelectionProvider.maxTextLength else { return nil }
        return text
    }

    func matches(source: String) -> Bool {
        guard !isCaret, !source.isEmpty, let selection else { return false }
        return selection.trimmingCharacters(in: .whitespacesAndNewlines) == source
    }

    func stillMatches() -> Bool {
        guard let editor, !app.isTerminated,
              let now = Self.readEditor(pid: app.processIdentifier, limit: isCaret ? 0 : SelectionProvider.maxTextLength) else { return false }
        return CFEqual(editor, now.editor) && range == now.range && selection == now.selection
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.app == rhs.app, lhs.range == rhs.range, lhs.selection == rhs.selection else { return false }
        if let left = lhs.editor, let right = rhs.editor { return CFEqual(left, right) }
        return lhs.editor == nil && rhs.editor == nil
    }

    private nonisolated struct Snapshot: @unchecked Sendable {
        let editor: AXUIElement
        let range: NSRange
        let selection: String?
    }

    static func capture(in app: NSRunningApplication, caretOnly: Bool = false) -> Self? {
        guard !app.isTerminated,
              let snapshot = readEditor(pid: app.processIdentifier, limit: caretOnly ? 0 : SelectionProvider.maxTextLength)
        else { return nil }
        return Self(app: app, editor: snapshot.editor, range: snapshot.range, selection: snapshot.selection)
    }

    /// 只读文档的划词优先于指针偶然停留的图片，不赋予写回权限。
    static func readOnlySelection(in app: NSRunningApplication) -> String? {
        guard !app.isTerminated, let text = readEditor(pid: app.processIdentifier,
            limit: SelectionProvider.maxTextLength, requiresWritable: false)?.selection?
            .trimmingCharacters(in: .whitespacesAndNewlines), hasSelectionText(text) else { return nil }
        return text
    }

    /// 只读网页也可能提供精确选区。此入口只返回匹配与否，不构造可写目标。
    static func verifiesSelection(_ text: String, in app: NSRunningApplication) -> Bool {
        guard !app.isTerminated, !text.isEmpty,
              let snapshot = readEditor(pid: app.processIdentifier, limit: SelectionProvider.maxTextLength,
                                        requiresWritable: false),
              let selection = snapshot.selection else { return false }
        return selection.trimmingCharacters(in: .whitespacesAndNewlines) == text
    }

    /// 读取聚焦控件、选区范围和有选区时的原文，不读取整个输入框。
    /// 浏览器正文、受保护输入框和未实现 AX 编辑接口的应用均只提供复制。
    private nonisolated static func readEditor(pid expected: pid_t, limit: Int, requiresWritable: Bool = true) -> Snapshot? {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              expected != ProcessInfo.processInfo.processIdentifier else { return nil }
        let application = AXUIElementCreateApplication(expected)
        AXUIElementSetMessagingTimeout(application, 0.1)
        func attribute(_ target: AXUIElement, _ key: String) -> CFTypeRef? {
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(target, key as CFString, &result) == .success else { return nil }
            return result
        }
        guard let focus = attribute(application, kAXFocusedUIElementAttribute),
              CFGetTypeID(focus) == AXUIElementGetTypeID() else { return nil }
        let editor = focus as! AXUIElement
        AXUIElementSetMessagingTimeout(editor, 0.1)
        var pid: pid_t = 0
        func writable(_ key: String) -> Bool {
            var result = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(editor, key as CFString, &result) == .success && result.boolValue
        }
        guard AXUIElementGetPid(editor, &pid) == .success, pid == expected,
              attribute(editor, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else { return nil }
        guard let value = attribute(editor, kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var selected = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &selected),
              selected.location >= 0, selected.location != NSNotFound,
              selected.length >= 0, selected.length <= limit else { return nil }
        guard !requiresWritable || writable(kAXSelectedTextAttribute) else { return nil }
        let text: String?
        if selected.length > 0 {
            guard let raw = attribute(editor, kAXSelectedTextAttribute) as? String,
                  raw.utf16.count == selected.length else { return nil }
            text = raw
        } else {
            text = nil
        }
        return Snapshot(editor: editor, range: NSRange(location: selected.location, length: selected.length), selection: text)
    }

    #if DEBUG
    /// 离屏渲染和测试只模拟按钮能力；没有真实控件，绝不会通过 stillMatches()。
    static func preview(source: String, app: NSRunningApplication = .current, location: Int = 0) -> Self {
        Self(app: app, editor: nil, range: NSRange(location: location, length: source.utf16.count),
             selection: source.isEmpty ? nil : source)
    }
    #endif
}
