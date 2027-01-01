import AppKit
import Carbon
import ScreenCaptureKit

/// 只在内存中暂存最后一次指向。鼠标事件不读取控件内容、不取像素，也不发请求。
@MainActor
final class PointedSelection {
    static let shared = PointedSelection()

    private let copies: RecentImageCopy
    private var dragged = false
    private(set) var motion = 0
    private var lastMotion: TimeInterval?
    private var activePID: pid_t?

    private let mouseLocation: () -> CGPoint
    private let copySelection: (TimeInterval) async -> SelectionProvider.Capture

    init(copies: RecentImageCopy? = nil, mouseLocation: @escaping () -> CGPoint = { NSEvent.mouseLocation },
         copySelection: @escaping (TimeInterval) async -> SelectionProvider.Capture = {
             await SelectionProvider.capture(timeout: $0, forAction: true)
         }) {
        self.copies = copies ?? .shared
        self.mouseLocation = mouseLocation
        self.copySelection = copySelection
    }

    struct Click: Equatable {
        let pid: pid_t
        let windowID: CGWindowID
        let point: CGPoint  // Quartz 全局坐标，主屏左上角为原点
        let right: Bool
        let time: TimeInterval
        var hover = false

        var label: String { hover ? "悬停图片" : (right ? "右键图片" : "点选图片") }

        func matches(pid: pid_t, now: TimeInterval) -> Bool {
            self.pid == pid && now >= time && now - time <= 12
        }
    }

    private enum Pending {
        case click(Click, version: Int)
        case screenshot(ClipboardImageProvenance.Ticket?, Data?, TimeInterval, version: Int)
    }
    private var pending: Pending?
    private var monitor: Any?
    private var activation: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var cleanup: Task<Void, Never>?
    private(set) var revision = 0

    func start() {
        guard monitor == nil else { return }
        copies.start()
        activePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clear()
                self?.copies.discard()
            }
        }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel]) { [weak self] event in
            guard let self else { return }
            if event.type == .scrollWheel {
                self.noteScroll(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)
                return
            }
            if event.type == .leftMouseDragged {
                self.clear()
                self.dragged = true
                self.expire(after: 12)
                self.copies.discard()
                return
            }
            let right = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
            if right { self.copies.discard() } else { self.copies.requireReview() }
            guard let cg = event.cgEvent, !IsSecureEventInputEnabled() else { self.clear(); return }
            let target = pid_t(clamping: cg.getIntegerValueField(.eventTargetUnixProcessID))
            let pid = target > 0 ? target : NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard let pid, pid != ProcessInfo.processInfo.processIdentifier else { self.clear(); return }
            let window = CGWindowID(clamping: cg.getIntegerValueField(.mouseEventWindowUnderMousePointer))
            self.record(Click(pid: pid, windowID: window, point: cg.location,
                              right: right, time: event.timestamp))
        }
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notice in
            MainActor.assumeIsolated {
                guard let self, let app = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self.noteActivation(pid: app.processIdentifier)
            }
        }
    }

    func stop() {
        copies.stop()
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        sleepObserver = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        monitor = nil
        activation = nil
        clear()
    }

    func noteActivation(pid: pid_t) {
        guard activePID != pid else { return }
        activePID = pid
        copies.requireReview()
        if case .screenshot = pending { return }
        if case .click(let click, _) = pending, click.pid == pid { return }
        clear()
    }

    /// 换图和滚动可能在一次按键内结束。旧坐标作废，允许原窗口的悬停位置重新定位。
    func noteScroll(dx: CGFloat, dy: CGFloat) {
        guard dx != 0 || dy != 0 else { return }
        motion &+= 1
        lastMotion = ProcessInfo.processInfo.systemUptime
        forgetPending()
    }

    func clear() {
        revision &+= 1
        lastMotion = nil
        forgetPending()
    }

    private func forgetPending() {
        dragged = false
        pending = nil
        cleanup?.cancel()
        cleanup = nil
    }

    private func expire(after seconds: Int) {
        cleanup = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            // 定时到期只影响下一次按键，不撤销已经在读取的请求。
            self?.forgetPending()
        }
    }

    func record(_ click: Click, on board: NSPasteboard = .general) {
        clear()
        pending = .click(click, version: board.changeCount)
        expire(after: 12)
    }

    func recordScreenshot(ticket: ClipboardImageProvenance.Ticket? = nil, data: Data? = nil,
                          on board: NSPasteboard = .general, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        clear()
        guard ticket != nil || data != nil else { return }
        pending = .screenshot(ticket, data, now, version: board.changeCount)
        expire(after: 30)
    }

    func consumeScreenshot(on board: NSPasteboard = .general,
                           now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> SelectionProvider.Capture? {
        guard case .screenshot(let ticket, let data, let time, let version) = pending else { return nil }
        forgetPending()
        guard board.changeCount == version, now >= time, now - time <= 30, !IsSecureEventInputEnabled() else { return nil }
        if let ticket, ClipboardImageProvenance.ticket(on: board) != ticket { return nil }
        guard let bytes = data ?? board.data(forType: .png) ?? board.data(forType: .tiff),
              let ref = try? ActionReference(data: bytes) else { return .init(failure: .unsupported) }
        guard board.changeCount == version else { return .init(failure: .clipboardChanged) }
        if board.name == copies.board.name { copies.discard(now: now) }
        return .init(image: ref.attachment, actionReference: ref, label: ticket?.label ?? "截图", copyVersion: version)
    }

    func click(for pid: pid_t, on board: NSPasteboard = .general,
               now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Click? {
        guard case .click(let click, let version) = pending, board.changeCount == version,
              click.matches(pid: pid, now: now) else { return nil }
        return click
    }

    /// 先锁定指针和窗口，再显示 KoK 浮窗。鼠标移到菜单项不改变右键目标。
    struct Request {
        let version: Int
        let revision: Int
        let click: Click?
        let pointer: Click?
        let dragged: Bool
        var motion = 0

        var targets: [Click] {
            if let click, click.right { return [click] }
            guard let pointer else { return click.map { [$0] } ?? [] }
            // 切到下一张图后不能退回上一张的点击位置。即使位置未动也重新读取像素。
            if let click, click.windowID == pointer.windowID, click.point == pointer.point { return [click] }
            return [pointer]
        }
    }

    func request(for app: NSRunningApplication, at location: CGPoint? = nil) -> Request {
        let pid = app.processIdentifier
        // 按键可能早于切回看图器的激活通知，先同步已确认的前台应用。
        if NSWorkspace.shared.frontmostApplication == app { noteActivation(pid: pid) }
        let now = ProcessInfo.processInfo.systemUptime
        let saved = click(for: pid, on: copies.board, now: now)
        var pointer: Click?
        if app.bundleIdentifier != "com.apple.finder", saved?.right != true,
           !IsSecureEventInputEnabled(), let top = NSScreen.screens.first?.frame.maxY {
            let mouse = location ?? mouseLocation()
            let point = CGPoint(x: mouse.x, y: top - mouse.y)
            let number = Self.windowNumber(at: mouse)
            if let source = ImageHit.windowAtPointer(point, number: number),
               source.pid != ProcessInfo.processInfo.processIdentifier,
               source.pid == pid || (app == .current &&
                NSRunningApplication(processIdentifier: source.pid)?.bundleIdentifier != "com.apple.finder") {
                pointer = Click(pid: source.pid, windowID: source.id, point: point, right: false, time: now, hover: true)
            } else if number > 0, app != .current, ImageHit.bounds(of: number, pid: pid) != nil {
                pointer = Click(pid: pid, windowID: number, point: point, right: false, time: now, hover: true)
            }
        }
        return Request(version: copies.board.changeCount, revision: revision, click: saved,
                       pointer: pointer, dragged: dragged, motion: motion)
    }

    /// orderOut 后窗口服务器仍可能短暂返回已关闭的提问框。只跳过自己的隐藏窗口和透明提示。
    static func windowNumber(at mouse: CGPoint) -> CGWindowID {
        var below = 0
        for _ in 0..<6 {
            let id = NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: below)
            guard id > 0, id != below else { return 0 }
            guard let own = NSApp?.window(withWindowNumber: id),
                  !own.isVisible || own.ignoresMouseEvents || own.alphaValue == 0 else {
                return CGWindowID(clamping: id)
            }
            below = id
        }
        return 0
    }

    func takePreparedImage() -> SelectionProvider.Capture? {
        // 复制的截图也走当前剪贴板，只消费一次。超时或切换窗口后仍能预览。
        if let copied = copies.take() {
            if copied.image != nil { clear() }
            return copied
        }
        return consumeScreenshot(on: copies.board)
    }

    /// 先取已复制的图片。部分浏览器在快捷键按下后才写完位图，留一小段时间再尝试模拟复制。
    func prepared(for request: Request, activePID: pid_t? = nil) async -> SelectionProvider.Capture? {
        guard !Task.isCancelled, revision == request.revision else { return .init(failure: .focusChanged) }
        let version = copies.board.changeCount
        if request.click?.right != true, version == request.version,
           let ready = takePreparedImage(), ready.failure != .invalidCopy, ready.failure != .clipboardChanged { return ready }
        if !request.dragged {
            // Chromium 的第一次命中可能只会触发异步刷新。借剪贴板等待期请求一次命中测试，
            // 不读控件文字、不采集像素、不使用过期的响应。没有按键时不跟踪鼠标。
            let warmup: Task<Void, Never>?
            if let activePID, let pointer = request.pointer, pointer.windowID != 0, request.click?.right != true,
               pointer.pid == activePID, request.motion == motion, AXIsProcessTrusted() {
                warmup = Task.detached(priority: .userInitiated) {
                    guard !Task.isCancelled, !IsSecureEventInputEnabled(),
                          ImageHit.bounds(of: pointer.windowID, pid: pointer.pid)?.contains(pointer.point) == true
                    else { return }
                    let app = AXUIElementCreateApplication(pointer.pid)
                    AXUIElementSetMessagingTimeout(app, 0.06)
                    var ignored: AXUIElement?
                    AXUIElementCopyElementAtPosition(app, Float(pointer.point.x), Float(pointer.point.y), &ignored)
                }
            } else { warmup = nil }
            defer { warmup?.cancel() }
            do { try await Task.sleep(for: .milliseconds(85)) }
            catch { return .init(failure: .focusChanged) }
        }
        guard !Task.isCancelled, revision == request.revision else { return .init(failure: .focusChanged) }
        if copies.board.changeCount == request.version {
            guard request.click?.right != true else { return nil }
            if !copies.mayBeWritingBitmap() { return takePreparedImage() }
        }
        // 复制可能已在按键前开始，结束时版本号不一定改变。等待期间不发 ⌘C。
        var failure = SelectionProvider.Failure.clipboardChanged
        for delay in [0, 40, 60, 80] {
            if delay > 0 {
                do { try await Task.sleep(for: .milliseconds(delay)) }
                catch { return .init(failure: .focusChanged) }
            }
            guard !Task.isCancelled, revision == request.revision, request.motion == motion,
                  activePID == nil || NSWorkspace.shared.frontmostApplication?.processIdentifier == activePID
            else { return .init(failure: .focusChanged) }
            guard !IsSecureEventInputEnabled() else { return .init(failure: .secure) }
            let types = copies.board.types ?? []
            guard !RecentImageCopy.isPrivate(types),
                  types.isEmpty || types.contains(where: ActionImage.bitmapTypes.contains) else { break }
            copies.requireReview()
            guard var ready = takePreparedImage() else { continue }
            if let reason = ready.failure, reason == .invalidCopy || reason == .clipboardChanged {
                failure = reason
                continue
            }
            if ready.image != nil { ready.needsImageReview = true }
            return ready
        }
        if copies.board.changeCount == request.version, copies.board.types?.isEmpty != false {
            return nil // 用户只是清空了剪贴板，继续检查当前选区。
        }
        return .init(failure: failure)
    }

    /// 提问键与 AI 动作共用。本地文件优先取 Finder 选区，不截取图标。
    func capture(from app: NSRunningApplication, forAction: Bool, request explicit: Request? = nil,
                 imageOnly: Bool = false) async -> SelectionProvider.Capture {
        let request = explicit ?? request(for: app)
        func focused() -> Bool {
            !Task.isCancelled && !app.isTerminated && NSWorkspace.shared.frontmostApplication == app && !IsSecureEventInputEnabled()
        }
        guard !IsSecureEventInputEnabled() else { return .init(failure: .secure) }
        guard focused() else { return .init(failure: .focusChanged) }
        let ready = await prepared(for: request, activePID: app.processIdentifier)
        guard focused() else { return .init(failure: .focusChanged) }
        if let ready { return ready }
        // 提问框持有键盘焦点时，不模拟复制。外部网页或明确重选的原生图片仍须核对窗口。
        if app == .current, request.pointer == nil { return .init() }
        guard AXIsProcessTrusted() else { return .init(failure: .permission) }
        func valid() -> Bool {
            focused() && revision == request.revision && AXIsProcessTrusted()
        }
        let finder = app.bundleIdentifier == "com.apple.finder"
        var caret: WriteBackTarget?
        if !imageOnly, !finder, app != .current, request.click?.right != true {
            if let origin = WriteBackTarget.capture(in: app), origin.stillMatches() {
                if let text = origin.selectedText {
                    return .init(text: text, sourceApp: app, writeBackTarget: origin)
                }
                if origin.isCaret { caret = origin }
            } else if let text = WriteBackTarget.readOnlySelection(in: app) {
                return .init(text: text, sourceApp: app)
            }
        }
        guard valid() else { return .init(failure: .focusChanged) }
        func pointedImage() async -> SelectionProvider.Capture? {
            guard let target = request.targets.first, target.pid == app.processIdentifier ||
                (app == .current && target.hover && target.windowID != 0) else { return nil }
            let source: ImageHit.Source = target.pid == app.processIdentifier ? .foreground :
                (imageOnly ? .retarget : .externalWeb)
            return await readImage(request, active: app, source: source, caret: caret != nil, valid: valid)
        }
        if !finder, !request.dragged {
            if let result = await pointedImage() { return result }
            if let caret, request.click == nil { return .init(sourceApp: app, writeBackTarget: caret) }
        }
        guard valid() else { return .init(failure: .focusChanged) }
        // 在已打开的提问框中换图，失败时不要向浏览器或编辑器发送复制命令。
        if imageOnly { return .init(failure: .unreadableImage) }
        guard app != .current else { return .init() }
        guard copies.board.changeCount == request.version else { return .init(failure: .clipboardChanged) }
        let beforeCopy = motion
        var result = await copySelection(forAction ? 0.6 : 0.42)
        guard valid() else { return .init(failure: .focusChanged) }
        if let text = result.text, result.image == nil, !WriteBackTarget.hasSelectionText(text) {
            return .init(failure: .unreadableImage)
        }
        if result.image != nil && !finder {
            guard motion == beforeCopy else { return .init(failure: .movingImage) }
            // 微信等看图器可以复制当前图，却不一定公开图片控件。仅展示本次读到的位图。
            result.label = "当前图片"
            result.needsImageReview = true
        }
        if !finder, request.dragged, result.isEmpty, result.failure == .timeout, let hit = await pointedImage() { return hit }
        return result
    }

    func resolveTargets(_ request: Request, valid: () -> Bool,
                        read: (Click) async -> SelectionProvider.Capture?) async -> SelectionProvider.Capture? {
        guard let target = request.targets.first else { return nil }
        func interrupted() -> SelectionProvider.Capture? {
            if Task.isCancelled || !valid() { return .init(failure: .focusChanged) }
            if copies.board.changeCount != request.version { return .init(failure: .clipboardChanged) }
            if target.right && request.motion != motion { return .init(failure: .movingImage) }
            return nil
        }
        // 只对按键时锁定的落点重试，给后续复制和语音收尾留时间。菜单、拖选不扩大搜索。
        let delays = target.right || request.dragged || request.pointer == nil ? [0, 80] : [0, 65, 110, 160]
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(900)
        var sawUnstableImage = false
        var motionInterruptions = 0
        for delay in delays {
            if let failure = interrupted() { return failure }
            if clock.now + .milliseconds(delay) >= deadline { break }
            if delay > 0 {
                do { try await Task.sleep(for: .milliseconds(delay)) }
                catch { return .init(failure: .focusChanged) }
                if let failure = interrupted() { return failure }
            }
            while let lastMotion, ProcessInfo.processInfo.systemUptime - lastMotion < 0.09 {
                if clock.now >= deadline { return .init(failure: .movingImage) }
                do { try await Task.sleep(for: .milliseconds(30)) }
                catch { return .init(failure: .focusChanged) }
                if let failure = interrupted() { return failure }
            }
            guard clock.now < deadline else { break }
            let generation = motion
            let result = await read(target)
            if let failure = interrupted() { return failure }
            if generation != motion {
                motionInterruptions += 1
                if motionInterruptions >= 2 { return .init(failure: .movingImage) }
                continue
            }
            guard var result else { continue }
            if result.failure == .unreadableImage {
                sawUnstableImage = true
                continue
            }
            if result.image != nil {
                result.label = target.label
                result.needsImageReview = true
            }
            return result
        }
        // 读到过图片但复核失败，不能回退到旧选区或把问题当作无附件语音发送。
        if motionInterruptions > 0 { return .init(failure: .movingImage) }
        if sawUnstableImage { return .init(failure: .unreadableImage) }
        if target.right { return .init(failure: .rightClickMiss) }
        return nil
    }

    func readImage(_ request: Request, active app: NSRunningApplication, source: ImageHit.Source,
                   caret: Bool, valid: () -> Bool) async -> SelectionProvider.Capture? {
        var attempt = 0
        // 仅保留本次按键里验证失败的几何信息，不保留任何像素。
        var misses: [ImageHit] = []
        var lastMotion = motion
        let start = ContinuousClock.now
        let result = await resolveTargets(request, valid: valid) { click in
            attempt += 1
            if lastMotion != motion {
                misses.removeAll()
                lastMotion = motion
            }
            let visual = attempt >= 2 && !request.dragged && !click.right && !caret
                && request.pointer?.windowID == click.windowID && click.windowID != 0
            let barePage = attempt >= 3 && misses.contains { $0.kind == .pageIcon }
            let hit = await Task.detached(priority: .userInitiated) {
                ImageHit.find(click, allowVisualSearch: visual, source: source, searchBarePage: barePage)
            }.value
            guard let hit else { return nil }
            guard !Task.isCancelled, valid(), !IsSecureEventInputEnabled(),
                  NSWorkspace.shared.frontmostApplication == app else { return .init(failure: .focusChanged) }
            guard ScreenshotCapture.hasPermission else {
                return hit.isVisualSearch ? nil : .init(failure: .screenPermission)
            }
            // 仍会重新定位，但同一小块空白不重复采集。图片容器可能要等懒加载，再给一次机会。
            let limit = if case .webPicture = hit.kind { 2 } else { 1 }
            if misses.filter({ $0 == hit }).count >= limit { return nil }
            do {
                guard let (reference, area) = try await hit.read(click, activePID: app.processIdentifier, source: source)
                else {
                    misses.append(hit)
                    return nil
                }
                return .init(image: reference.attachment, actionReference: reference, screenRect: area, sourceApp: app)
            } catch { return .init(failure: .unreadableImage) }
        }
        Diagnostics.log("指向取图  探测次数=\(attempt)  命中=\(result?.image != nil)  用时=\(start.duration(to: .now))")
        return result
    }
}

nonisolated extension ImageHit {
    static func find(_ click: PointedSelection.Click, allowVisualSearch: Bool, source: Source = .foreground,
                     searchBarePage: Bool = false) -> ImageHit? {
        let window = bounds(of: click.windowID, pid: click.pid)
        if source != .foreground && (window == nil || !click.hover || click.right) { return nil }
        return locate(pid: click.pid, point: click.point, right: click.right, expectedWindow: window,
                      allowVisualSearch: allowVisualSearch, source: source, searchBarePage: searchBarePage)
    }

    @MainActor func read(_ click: PointedSelection.Click, activePID: pid_t, source: Source = .foreground) async throws -> (ActionReference, CGRect)? {
        guard (source == .foreground) == (click.pid == activePID) else { throw ScreenshotCapture.CaptureError.cancelled }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        // 只允许来源窗口，以免把右键菜单、KoK 浮窗或别的应用叠进图片。
        guard !Task.isCancelled, !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == activePID,
              let target = content.windows.first(where: {
                  $0.owningApplication?.processID == click.pid &&
                  (click.windowID == 0 ? $0.windowLayer == 0 : click.windowID == $0.windowID) &&
                  $0.windowLayer >= 0 && $0.windowLayer <= CGWindowLevelForKey(.floatingWindow) &&
                  Self.sameWindow(window, $0.frame)
              }),
              let display = content.displays.first(where: { $0.frame.contains(click.point) })
        else { throw ScreenshotCapture.CaptureError.cancelled }
        let region: CGRect
        if kind == .linkGraphic {
            guard target.frame.contains(rect), display.frame.contains(rect), rect.contains(click.point)
            else { throw ScreenshotCapture.CaptureError.cancelled }
            region = rect
        } else {
            guard let clipped = Self.bounded(rect, at: click.point, in: target.frame, viewport: display.frame)
            else { throw ScreenshotCapture.CaptureError.cancelled }
            region = clipped
        }
        let filter = SCContentFilter(display: display, including: [target])
        let config = SCStreamConfiguration()
        config.sourceRect = region.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        let scale = min(CGFloat(filter.pointPixelScale), 4096 / max(region.width, region.height))
        config.width = max(1, Int(region.width * scale))
        config.height = max(1, Int(region.height * scale))
        config.showsCursor = false
        let bitmap = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard !Task.isCancelled else { throw ScreenshotCapture.CaptureError.cancelled }
        // 像素检测和 AX 复核均放在后台，避免挡住松键、录音或浮窗输入。
        let selected = await Task.detached(priority: .userInitiated) {
            self.selectedImage(bitmap, in: region, at: click.point)
        }.value
        guard let selected else { return nil }
        let verified = await Task.detached(priority: .userInitiated) {
            Self.find(click, allowVisualSearch: self.isVisualSearch, source: source, searchBarePage: self.kind == .isolatedPhoto)
        }.value
        guard !Task.isCancelled, verified == self, !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == activePID
        else { throw ScreenshotCapture.CaptureError.cancelled }
        guard let data = NSBitmapImageRep(cgImage: selected.image).representation(using: .png, properties: [:])
        else { throw ScreenshotCapture.CaptureError.cancelled }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let area = CGRect(x: selected.rect.minX, y: top - selected.rect.maxY,
                          width: selected.rect.width, height: selected.rect.height)
        return (try ActionReference(data: data), area)
    }
}
