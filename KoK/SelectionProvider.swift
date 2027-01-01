//
//  SelectionProvider.swift
//  KoK
//
//  抓取当前选中的内容（文本或图片）。
//
//  不同应用的 AX 选区支持不一。读取内容借用 ⌘C，写回能力则必须由 AX 证明。
//  两个关键点：
//  1. 必须确认剪贴板**真的变了**才当作选中内容，否则什么都没选中时
//     会把上一次复制的旧内容当上下文塞给模型——比不带上下文更糟。
//  2. 剪贴板一变就立刻返回，不要固定轮询满超时（旧实现无选中时要空等 1 秒）。
//

import AppKit
import Carbon

@MainActor
enum SelectionProvider {
    enum Failure: Equatable {
        case secure, permission, timeout, unsupported, focusChanged, screenPermission, unreadableImage
        case invalidCopy, multipleImages, movingImage, clipboardChanged, rightClickMiss
    }
    
    struct Capture: Equatable {
        var text: String?
        var image: ImageAttachment?
        var actionReference: ActionReference?
        /// 文本被截断时置为 true，界面上要给用户提示
        var truncated = false
        /// 上下文 chip 的自定义文案；nil 时显示「选中文本 N 字」
        var label: String?
        var copyVersion: Int?
        /// 页面轮播时同一个坐标可能已经换图。只通过坐标定位的图片需要核对。
        var needsImageReview = false
        /// 仅用于本机高亮，采用 AppKit 屏幕坐标。不会编入请求。
        var screenRect: CGRect?
        /// 抓取时刻的前台 App。「替换选中文本」时切回它再模拟 ⌘V，
        /// 否则结果会粘到 KoK 自己（或用户后来切过去的 App）身上
        var sourceApp: NSRunningApplication?
        var writeBackTarget: WriteBackTarget?
        var failure: Failure? = nil
        
        var isEmpty: Bool { text == nil && image == nil }
    }
    
    /// 单选文本最多带这么多字符，避免一次全选把请求撑爆
    static let maxTextLength = 20_000

    // 系统剪贴板只有一份。旧任务即便被取消，也先等已发出的复制操作完成恢复。
    private(set) static var borrowingClipboard = false
    
    /// 模拟 ⌘C 抓取选中内容；没选中任何东西时返回空 Capture。
    /// - Parameter timeout: 等待剪贴板变化的最长时间
    static func capture(timeout: TimeInterval = 0.6, textOnly: Bool = false, forAction: Bool = false) async -> Capture {
        let originalApp = NSWorkspace.shared.frontmostApplication
        while borrowingClipboard {
            do { try await Task.sleep(nanoseconds: 20_000_000) } catch { return Capture() }
        }
        guard !Task.isCancelled, let originalApp,
              NSWorkspace.shared.frontmostApplication == originalApp else { return Capture(failure: .focusChanged) }
        borrowingClipboard = true
        defer { borrowingClipboard = false }
        // 写回延迟恢复不能被当作刚刚复制的选区，否则原剪贴板可能被发送给模型。
        let pendingOrigin = WriteBack.hasPendingPaste(on: .general) ? WriteBackTarget.capture(in: originalApp) : nil
        if let pendingOrigin, let text = pendingOrigin.selectedText {
            guard pendingOrigin.stillMatches(), NSWorkspace.shared.frontmostApplication == originalApp,
                  AXIsProcessTrusted(), !IsSecureEventInputEnabled(), !Task.isCancelled else {
                return Capture(failure: .focusChanged)
            }
            return Capture(text: text, sourceApp: originalApp, writeBackTarget: pendingOrigin)
        }
        await WriteBack.waitForPendingPaste(on: .general)
        guard !Task.isCancelled else { return Capture() }
        if let pendingOrigin, !pendingOrigin.stillMatches() { return Capture(failure: .focusChanged) }
        let capture = await Task { @MainActor in
            await captureOnce(from: originalApp, timeout: timeout, textOnly: textOnly, forAction: forAction)
        }.value
        guard !Task.isCancelled, NSWorkspace.shared.frontmostApplication == originalApp else { return Capture(failure: .focusChanged) }
        return capture
    }

    private static func captureOnce(from sourceApp: NSRunningApplication, timeout: TimeInterval, textOnly: Bool, forAction: Bool) async -> Capture {
        guard NSWorkspace.shared.frontmostApplication == sourceApp else { return Capture(failure: .focusChanged) }
        guard !IsSecureEventInputEnabled() else { return Capture(failure: .secure) }
        guard AXIsProcessTrusted() else { return Capture(failure: .permission) }
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        // 借剪贴板之前先留一份，读完选中内容再还回去
        let snapshot = ClipboardSnapshot(pasteboard)
        let started = Date()
        let origin = WriteBackTarget.capture(in: sourceApp)
        Diagnostics.log("capture: 来源App=\(sourceApp.localizedName ?? "?")")
        
        // 先看一眼「按快捷键之前」剪贴板里有没有 KoK 自己刚写进去的图片（例如 ⌥C 截图）。
        // 只认自己写的：用户很久以前复制的图片不能被当成这次的上下文。
        let existingOwnImage = textOnly || forAction ? nil : ownClipboardImage(in: pasteboard)
        
        Diagnostics.log("capture: 开始  辅助功能=已授权  changeCount=\(before)"
                        + "  按之前有自己写的图片=\(existingOwnImage != nil ? "是" : "否")")
        Diagnostics.log("capture: 剪贴板类型 = \(pasteboardTypes(pasteboard))")
        
        guard NSWorkspace.shared.frontmostApplication == sourceApp,
              pasteboard.changeCount == before else { return Capture() }
        guard !IsSecureEventInputEnabled() else { return Capture(failure: .secure) }
        guard AXIsProcessTrusted() else { return Capture(failure: .permission) }
        guard postCommand(key: 0x08) else { return Capture(failure: .unsupported) }
        
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let capturedChangeCount = pasteboard.changeCount
            if capturedChangeCount != before {
                guard !IsSecureEventInputEnabled() else { return Capture(failure: .secure) }
                guard NSWorkspace.shared.frontmostApplication == sourceApp else {
                    // 焦点切走后，仅当原控件证明内容是刚才的选区才归还，不能覆盖用户新复制的内容。
                    if let origin, !origin.isCaret, let text = pasteboard.string(forType: .string),
                       origin.matches(source: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        snapshot.restoreIfUnchanged(expected: capturedChangeCount, to: pasteboard)
                    }
                    return Capture(failure: .focusChanged)
                }
                let actionCopy = forAction && !textOnly
                var capture: Capture
                if actionCopy {
                    capture = await finishActionCopy(using: .shared, snapshot: snapshot,
                        firstVersion: capturedChangeCount, deadline: deadline) {
                        NSWorkspace.shared.frontmostApplication == sourceApp && AXIsProcessTrusted() && !IsSecureEventInputEnabled()
                    }
                    if capture.failure != nil { return capture }
                } else {
                    capture = read(from: pasteboard, textOnly: textOnly, forAction: forAction)
                    guard pasteboard.changeCount == capturedChangeCount else { return Capture(failure: .focusChanged) }
                }
                if capture.isEmpty && capture.failure == nil { capture.failure = .unsupported }
                capture.sourceApp = sourceApp
                if !capture.truncated, let text = capture.text, origin?.matches(source: text) == true {
                    capture.writeBackTarget = origin
                }
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                Diagnostics.log("capture: 剪贴板已变  \(ms)ms  changeCount=\(before)→\(capturedChangeCount)"
                                + "  文本=\(capture.text?.count ?? 0)字  图片=\(capture.image != nil ? "有" : "无")")
                
                // 给来源 App 一点时间把多种类型写完，再把用户原来的剪贴板还回去
                if !actionCopy {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                    guard snapshot.restoreIfUnchanged(expected: capturedChangeCount) else {
                        return Capture(failure: .focusChanged)
                    }
                }
                guard !IsSecureEventInputEnabled() else { return Capture(failure: .secure) }
                return capture
            }
            // 最后一次等待期间到达的图片也属于本轮。
            if Date() >= deadline { break }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        Diagnostics.log("capture: 超时  \(ms)ms  剪贴板始终没变。当前类型 = \(pasteboardTypes(pasteboard))")
        
        // 超时说明「模拟 ⌘C 没抓到任何选中内容」。
        // 文本此时严格不用旧内容——否则会把上次复制的文字误当成选中内容。
        // 图片只认 KoK 自己在这一次会话里写进剪贴板的那张（⌥C 截图 / 从 KoK 复制图片）：
        // 用户很久以前复制的图片不该被当成这次的上下文。
        guard pasteboard.changeCount == before, NSWorkspace.shared.frontmostApplication == sourceApp else {
            return Capture(failure: .focusChanged)
        }
        guard !IsSecureEventInputEnabled() else { return Capture(failure: .secure) }
        if let existingOwnImage {
            Diagnostics.log("capture: 采用 KoK 自己写入剪贴板的图片作为上下文（\(existingOwnImage.label)）"
                            + "  \(existingOwnImage.image.dimensionText)  \(existingOwnImage.image.sizeText)")
            return Capture(text: nil, image: existingOwnImage.image, label: existingOwnImage.label, sourceApp: sourceApp)
        }
        
        return Capture(sourceApp: sourceApp, writeBackTarget: origin?.isCaret == true ? origin : nil,
                       failure: origin?.isCaret == true ? nil : .timeout)
    }
    
    /// 结束这次临时复制。只有最初借用的版本可以恢复。解码结束和恢复之间仍可能有
    /// 新写入，允许再核实一次最终位图，但绝不再发 ⌘C，也不读取新版本的文字或路径。
    static func finishActionCopy(using copies: RecentImageCopy, snapshot: ClipboardSnapshot,
                                 firstVersion: Int, deadline: Date, valid: () -> Bool) async -> Capture {
        let board = copies.board
        var result = await readActionCopy(on: board, firstVersion: firstVersion, deadline: deadline, valid: valid)
        guard result.failure != .focusChanged, !Task.isCancelled, valid() else { return Capture(failure: .focusChanged) }
        if board.changeCount == firstVersion {
            guard snapshot.restoreIfUnchanged(expected: firstVersion, to: board, tracking: copies) else {
                return Capture(failure: .clipboardChanged)
            }
            return result
        }
        if result.copyVersion != board.changeCount {
            // 刚好在读取结束后发生变化，或首轮等到截止时间仍在更新。
            guard result.failure == nil || result.failure == .clipboardChanged || result.failure == .invalidCopy,
                  let types = board.types, !RecentImageCopy.isPrivate(types),
                  types.contains(where: ActionImage.bitmapTypes.contains) else {
                return Capture(failure: .clipboardChanged)
            }
            result = await readActionCopy(on: board, firstVersion: firstVersion,
                deadline: Date().addingTimeInterval(0.14), valid: valid)
        }
        guard !Task.isCancelled, valid() else { return Capture(failure: .focusChanged) }
        guard result.copyVersion == board.changeCount, result.image != nil else {
            return Capture(failure: result.failure ?? .clipboardChanged)
        }
        copies.discard()
        return result
    }

    /// 看图器可能分多次发布格式、占位数据和最终位图。只发一次 ⌘C，等同一版写稳再解码。
    /// 首次变化之后的版本无法证明归属，只能预览一张位图，不读文字、路径，也不能恢复旧快照。
    static func readActionCopy(on board: NSPasteboard, firstVersion: Int, deadline: Date,
                               valid: () -> Bool) async -> Capture {
        let clock = ContinuousClock()
        var since = clock.now
        let until = since + .seconds(max(0.08, min(0.38, deadline.timeIntervalSinceNow)))
        var version = board.changeCount
        var types = board.types ?? []
        var retryDecode = since

        while true {
            guard !Task.isCancelled, valid() else { return Capture(failure: .focusChanged) }
            guard !RecentImageCopy.isPrivate(types) else { return Capture(failure: .unsupported) }
            do { try await Task.sleep(for: .milliseconds(20)) }
            catch { return Capture(failure: .focusChanged) }
            guard valid() else { return Capture(failure: .focusChanged) }
            let current = board.changeCount
            let formats = board.types ?? []
            let now = clock.now
            guard !RecentImageCopy.isPrivate(formats) else { return Capture(failure: .unsupported) }
            if current != version || formats != types || board.changeCount != current {
                guard now < until else { return Capture(failure: .clipboardChanged) }
                version = current
                types = formats
                since = now
                retryDecode = now
                continue
            }

            let changed = version != firstVersion
            let bitmap = types.contains(where: ActionImage.bitmapTypes.contains)
            // 不在首个格式声明时读取临时文件路径。普通文字只需短暂确认。
            let settle: Duration = types.contains(.fileURL) && !bitmap ? .milliseconds(100) : .milliseconds(50)
            guard now - since >= settle else { continue }
            if bitmap {
                guard now >= retryDecode || now >= until else { continue }
                guard board.pasteboardItems?.count == 1 else { return Capture(failure: .multipleImages) }
                let reference = ActionReference.bitmap(on: board)
                guard !Task.isCancelled, valid() else { return Capture(failure: .focusChanged) }
                // 延迟提供的图像在 data(forType:) 或编码期间也可能更新版本。
                guard board.changeCount == version, board.types == types else {
                    if clock.now >= until { return Capture(failure: .clipboardChanged) }
                    continue
                }
                if let reference {
                    return Capture(image: reference.attachment, actionReference: reference,
                                   copyVersion: changed ? version : nil, needsImageReview: changed)
                }
                if now >= until { return Capture(failure: .invalidCopy) }
                retryDecode = now + .milliseconds(80)
            } else if types.contains(.fileURL) || types.contains(.string) || now >= until {
                guard !changed else { return Capture(failure: .clipboardChanged) }
                return read(from: board, forAction: true)
            }
        }
    }

    private static func pasteboardTypes(_ pasteboard: NSPasteboard) -> String {
        let types = pasteboard.types?.map(\.rawValue) ?? []
        return types.isEmpty ? "（空）" : types.joined(separator: ", ")
    }
    
    // MARK: - 读取
    
    /// 从剪贴板内容读出选中内容（内部可见：单元测试直接喂命名剪贴板）。
    /// 图片和文字同时存在时两者都带上——原先图片优先直接 return，文字被静默丢掉。
    static func read(from pasteboard: NSPasteboard, textOnly: Bool = false, forAction: Bool = false) -> Capture {
        var capture = Capture()
        
        // 动作只接收这次复制的图片，忽略随图附带的路径、文件名、网页地址等文字。
        if forAction && !textOnly {
            do {
                if let reference = try ActionReference.read(pasteboard) {
                    return Capture(image: reference.attachment, actionReference: reference)
                }
            } catch { return Capture(failure: .unsupported) }
            return read(from: pasteboard, textOnly: true)
        }

        // 复制图片 / 截图时剪贴板里是位图
        if !textOnly, let image = ImageEncoder.encode(pasteboard: pasteboard) {
            capture.image = image
        } else if !textOnly, let fileImage = imageFromFileURL(on: pasteboard) {
            // Finder 里复制图片文件：拿到的是文件路径
            capture.image = fileImage
        }
        
        if let raw = pasteboard.string(forType: .string) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                if text.count > maxTextLength {
                    capture.text = String(text.prefix(maxTextLength))
                    capture.truncated = true
                } else {
                    capture.text = text
                }
            }
        }
        
        return capture
    }
    
    /// 剪贴板里那张「KoK 自己刚写进去的图片」（⌥C 截图 / 从 KoK 复制图片）。
    /// 只有剪贴板仍停在 KoK 写入的那一版（changeCount 未变）才算——很久以前复制的图片不接受。
    static func ownClipboardImage(in pasteboard: NSPasteboard) -> (image: ImageAttachment, label: String)? {
        guard let label = ClipboardImageProvenance.labelIfOwned(by: pasteboard),
              let image = ImageEncoder.encode(pasteboard: pasteboard)
        else { return nil }
        return (image, label)
    }
    
    private static func imageFromFileURL(on pasteboard: NSPasteboard) -> ImageAttachment? {
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "gif", "tiff", "webp", "bmp"]
        
        let urls: [URL]
        if let objects = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] {
            urls = objects
        } else {
            urls = []
        }
        
        for url in urls where url.isFileURL {
            guard imageExtensions.contains(url.pathExtension.lowercased()) else { continue }
            if let data = try? Data(contentsOf: url), let encoded = ImageEncoder.encode(data: data) {
                return encoded
            }
        }
        return nil
    }
    
    // MARK: - 模拟 ⌘C / ⌘V

    /// 模拟 ⌘V（替换选中文本用：把结果粘回原 App 的选区上）
    static func simulatePaste() -> Bool {
        postCommand(key: 0x09)   // V
    }
    
    private static func postCommand(key: CGKeyCode) -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        let cmdKey: CGKeyCode = 0x37
        
        guard let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: cmdKey, keyDown: true),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false),
              let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: cmdKey, keyDown: false)
        else { return false }
        
        cmdDown.flags = .maskCommand
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        cmdUp.flags = []
        if key == 0x08 {
            for event in [cmdDown, keyDown, keyUp, cmdUp] {
                event.setIntegerValueField(.eventSourceUserData, value: FunctionKeyMonitor.copyMarker)
            }
        }
        
        // 提问键按下时可能仍按着 ⌘。只发送复制键，不提前释放用户的修饰键。
        let holdingCommand = CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
        if !holdingCommand { cmdDown.post(tap: .cghidEventTap) }
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        if !holdingCommand { cmdUp.post(tap: .cghidEventTap) }
        return true
    }
}

// MARK: - 剪贴板图片的归属

/// 记录「KoK 自己刚放进剪贴板的那张图片」。
///
/// 抓取超时会回退采用剪贴板里已有的图片（截图后直接按住 ⌘3 就是把截图当上下文）。
/// 但只认这一次自己写进去的：用户很久以前复制的图片不能被当成这次的上下文。
@MainActor
enum ClipboardImageProvenance {
    struct Ticket: Equatable {
        let id: UUID
        let label: String
        let isScreenshot: Bool
    }
    private static var lastWrite: (name: NSPasteboard.Name, changeCount: Int, ticket: Ticket)?
    
    /// KoK 自己把图片写进剪贴板之后调用
    static func noteWrite(to pasteboard: NSPasteboard, label: String, isScreenshot: Bool = false) {
        restore(Ticket(id: UUID(), label: label, isScreenshot: isScreenshot), on: pasteboard)
    }

    static func restore(_ ticket: Ticket, on pasteboard: NSPasteboard) {
        lastWrite = (pasteboard.name, pasteboard.changeCount, ticket)
    }

    static func ticket(on pasteboard: NSPasteboard) -> Ticket? {
        guard let lastWrite, lastWrite.name == pasteboard.name, lastWrite.changeCount == pasteboard.changeCount else { return nil }
        return lastWrite.ticket
    }
    
    /// 剪贴板此刻还是不是 KoK 自己刚写进去的那张图
    static func labelIfOwned(by pasteboard: NSPasteboard) -> String? {
        ticket(on: pasteboard)?.label
    }
    
    static func reset() { lastWrite = nil }
}

// MARK: - 剪贴板快照

/// 抓选区 / 替换文本都要临时借用剪贴板。
/// 借完把用户原来的内容放回去——「翻译一下」不该顺手清掉刚复制的东西。
struct ClipboardSnapshot {
    private let items: [[NSPasteboard.PasteboardType: Data]]
    private let imageTicket: ClipboardImageProvenance.Ticket?
    
    init(_ pasteboard: NSPasteboard = .general) {
        imageTicket = ClipboardImageProvenance.ticket(on: pasteboard)
        items = (pasteboard.pasteboardItems ?? []).map { item in
            var storage: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    storage[type] = data
                }
            }
            return storage
        }
    }
    
    /// 只有剪贴板还停在我们写的那一版时才恢复；
    /// 如果用户/别的 App 已经复制了新内容，就不要覆盖它。
    @discardableResult
    func restoreIfUnchanged(expected changeCount: Int, to pasteboard: NSPasteboard = .general,
                            tracking copies: RecentImageCopy? = nil) -> Bool {
        guard pasteboard.changeCount == changeCount else { return false }
        
        defer {
            if let copies, copies.board.name == pasteboard.name { copies.discard() }
            else if pasteboard.name == .general { RecentImageCopy.shared.discard() }
        }
        pasteboard.clearContents()
        guard !items.isEmpty else { return true }
        
        let restored = items.compactMap { storage -> NSPasteboardItem? in
            guard !storage.isEmpty else { return nil }
            let item = NSPasteboardItem()
            for (type, data) in storage {
                item.setData(data, forType: type)
            }
            return item
        }
        guard !restored.isEmpty else { return true }
        
        guard pasteboard.writeObjects(restored) else { return false }
        if let imageTicket { ClipboardImageProvenance.restore(imageTicket, on: pasteboard) }
        return true
    }
}

extension SelectionProvider.Capture {
    var questionHint: String? {
        switch failure {
        case .secure: "安全输入已开启，未读取选区。"
        case .permission: "读取选区需要辅助功能权限。"
        case .screenPermission: "已定位图片，读取画面需要屏幕录制权限。"
        case .unreadableImage: "未能确认图片范围，请框选图片。"
        case .invalidCopy: "无法读取复制的图片，请重新复制或框选。"
        case .multipleImages: "复制了多个项目，请只选一张图片。"
        case .focusChanged: "来源窗口已切换，请回到原图重试。"
        case .movingImage: "画面仍在变化，请停在图上再试。"
        case .clipboardChanged: "剪贴板已更新，请重新提问。"
        case .rightClickMiss: "未找到右键图片，可框选补图或复制图片后重试。"
        case .unsupported: "无法读取这个选区，请框选或重新选择。"
        case .timeout, nil: needsImageReview && image != nil ? "请核对图片后发送。" : nil
        }
    }
}
