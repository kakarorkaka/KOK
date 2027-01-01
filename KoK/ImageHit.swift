import AppKit
import Carbon

/// 优先使用明确的图片边界。网页搜索区域只能交给本机图片检测，不能作为附件。
nonisolated struct ImageHit: Equatable, Sendable {
    let rect: CGRect
    let window: CGRect
    enum Kind: Sendable, Equatable {
        case image, colorIcon, pageIcon, linkGraphic, isolatedPhoto
        case webPicture(CGRect), controlPicture(CGRect)
    }
    var kind: Kind = .image
    var isVisualSearch: Bool { kind != .image }

    /// 搜索区永远不能直接作为图片。只有裁出包含按键落点的独立图片或图标才返回。
    func selectedImage(_ bitmap: CGImage, in region: CGRect, at point: CGPoint) -> (image: CGImage, rect: CGRect)? {
        guard rect.contains(region), region.contains(point) else { return nil }
        if kind == .isolatedPhoto {
            guard region == rect else { return nil }
            return WebPicture.isolatedPhoto(bitmap, area: region, at: point)
        }
        if kind == .linkGraphic {
            guard region == rect, WebIcon.hasGraphic(bitmap) else { return nil }
            return (bitmap, region)
        }
        if case .controlPicture(let candidate) = kind {
            return WebPicture.crop(bitmap, area: region, at: point, candidate: candidate, allowIconFallback: false)
        }
        if case .webPicture(let candidate) = kind {
            return WebPicture.crop(bitmap, area: region, at: point, candidate: candidate)
        }
        if isVisualSearch { return WebIcon.crop(bitmap, in: region, at: point, allowLineArt: kind == .pageIcon) }
        return (bitmap, region)
    }

    static func bounded(_ frame: CGRect, at point: CGPoint, in window: CGRect, viewport: CGRect?) -> CGRect? {
        // AX 的单位是点。Retina 屏幕上一张 72 像素的网页图标往往只有 36 点。
        let short = min(frame.width, frame.height), long = max(frame.width, frame.height)
        guard [frame.origin.x, frame.origin.y, frame.size.width, frame.size.height, point.x, point.y].allSatisfy(\.isFinite),
              frame.size.width > 0, frame.size.height > 0, short >= 12,
              short >= 48 || long <= short * 4, frame.contains(point), window.contains(point) else { return nil }
        var rect = frame.intersection(window)
        if let viewport { rect = rect.intersection(viewport) }
        // 向内取整，避免把相邻内容带进来。
        rect = CGRect(x: ceil(rect.minX), y: ceil(rect.minY),
                      width: floor(rect.maxX) - ceil(rect.minX), height: floor(rect.maxY) - ceil(rect.minY))
        // 小图标必须基本完整。大图只露出一条边时，不能因此被当作小图标。
        guard rect.size.width >= 12, rect.size.height >= 12, rect.contains(point) else { return nil }
        if min(rect.width, rect.height) < 48 {
            guard rect.width >= frame.width * 0.85, rect.height >= frame.height * 0.85 else { return nil }
        }
        return rect
    }

    static func sameWindow(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        lhs.insetBy(dx: -2, dy: -2).contains(rhs) && rhs.insetBy(dx: -2, dy: -2).contains(lhs)
    }

    /// 只查按键前已锁定的窗口。鼠标可能移至菜单项，焦点窗口也可能临时变成菜单。
    static func bounds(of id: CGWindowID, pid: pid_t) -> CGRect? {
        guard id != 0,
              let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
              (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue == true,
              let rect = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: rect)
    }

    /// 窗口号可能为零。只以系统从前到后返回的首个可交互窗口为准，不穿过遮挡找图。
    static func windowAtPointer(_ point: CGPoint, number: CGWindowID) -> (pid: pid_t, id: CGWindowID)? {
        let options: CGWindowListOption = number == 0 ? [.optionOnScreenOnly, .excludeDesktopElements] : .optionIncludingWindow
        guard let windows = CGWindowListCopyWindowInfo(options, number) as? [[String: Any]] else { return nil }
        for info in windows {
            guard (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue == true,
                  let frame = info[kCGWindowBounds as String] as? NSDictionary,
                  CGRect(dictionaryRepresentation: frame)?.contains(point) == true,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.int32Value, layer >= 0,
                  (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0.01,
                  layer < CGWindowLevelForKey(.cursorWindow) else { continue }
            guard layer <= CGWindowLevelForKey(.floatingWindow),
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  pid > 0, id > 0 else { return nil }
            return (pid,id)
        }
        return nil
    }

    /// 浮窗持有焦点时，必须核实网页，或在明确换图时核实原生应用的图片节点。
    enum Source: Sendable {
        case foreground, externalWeb, retarget
    }

    /// 同进程的测试窗口不需要跨应用授权。
    static func locate(pid: pid_t, point: CGPoint, right: Bool, in sourceWindow: AXUIElement? = nil,
                       expectedWindow: CGRect? = nil, allowVisualSearch: Bool = false,
                       source: Source = .foreground, searchBarePage: Bool = false) -> ImageHit? {
        guard AXIsProcessTrusted() || pid == getpid(), !IsSecureEventInputEnabled() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.35
        AXUIElementSetMessagingTimeout(app, 0.08)
        func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
            return result
        }
        func element(_ parent: AXUIElement, _ key: String) -> AXUIElement? {
            guard let ref = value(parent, key), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            let item = ref as! AXUIElement
            AXUIElementSetMessagingTimeout(item, 0.08)
            return item
        }
        func frame(_ item: AXUIElement) -> CGRect? {
            var p = CGPoint.zero
            var s = CGSize.zero
            guard let pos = value(item, kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID(),
                  let size = value(item, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID(),
                  AXValueGetValue(pos as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s)
            else { return nil }
            return CGRect(origin: p, size: s)
        }
        // 一个横向标志可能叠着两个链接热区。只有同组中还有覆盖二者的完整图形时才取整幅。
        func graphicBounds(for link: AXUIElement, frame rect: CGRect) -> CGRect {
            guard let group = element(link, kAXParentAttribute), let outer = frame(group),
                  outer.width <= 360, outer.height <= 84, outer.width >= 2 * outer.height,
                  outer.contains(rect), outer.width > rect.width, outer.height == rect.height else { return rect }
            var count = 0
            guard AXUIElementGetAttributeValueCount(group, kAXChildrenAttribute as CFString, &count) == .success,
                  count == 3, let items = value(group, kAXChildrenAttribute) as? [AXUIElement] else { return rect }
            var links: [CGRect] = []
            var graphic: CGRect?
            for item in items {
                AXUIElementSetMessagingTimeout(item, 0.08)
                guard let role = value(item, kAXRoleAttribute) as? String, let box = frame(item),
                      AXUIElementGetAttributeValueCount(item, kAXChildrenAttribute as CFString, &count) == .success,
                      count == 0, outer.contains(box) else { return rect }
                if role == "AXLink", (value(item, kAXTitleAttribute) as? String) == "" { links.append(box) }
                if role == kAXGroupRole || role == kAXImageRole { graphic = box }
            }
            guard links.count == 2, links[0].union(links[1]) == outer, let graphic,
                  graphic.width == outer.width, graphic.height >= outer.height * 0.75,
                  graphic.contains(point) else { return rect }
            return graphic
        }
        func matches(_ window: AXUIElement) -> Bool {
            guard let rect = frame(window), rect.contains(point) else { return false }
            return expectedWindow.map { sameWindow($0, rect) } ?? true
        }
        func originalWindow() -> AXUIElement? {
            if let sourceWindow { return matches(sourceWindow) ? sourceWindow : nil }
            for key in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
                if let candidate = element(app, key), matches(candidate) { return candidate }
            }
            guard expectedWindow != nil, let windows = value(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
            for candidate in windows.prefix(12) {
                guard ProcessInfo.processInfo.systemUptime < deadline else { break }
                AXUIElementSetMessagingTimeout(candidate, 0.06)
                if matches(candidate) { return candidate }
            }
            return nil
        }
        guard let window = originalWindow(), let bounds = frame(window) else { return nil }
        var visualSearch: ImageHit?
        let hit = search(at: point, right: right, window: bounds) { probe in
            guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            var item: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(probe.x), Float(probe.y), &item) == .success,
                  var node = item else { return nil }
            var image: CGRect?
            var viewport: CGRect?
            var canSearch = allowVisualSearch && !right && expectedWindow != nil
            var barePage = false
            var inWebPage = false
            var reachedWindow = false
            var container: CGRect?
            var linkGraphic: CGRect?
            var leafControl = false
            var childless = false
            var leafButton = false
            let leaf = node
            for depth in 0..<36 {
                AXUIElementSetMessagingTimeout(node, 0.08)
                guard ProcessInfo.processInfo.systemUptime < deadline,
                      let role = value(node, kAXRoleAttribute) as? String else { return nil }
                if role == kAXMenuRole || role == kAXMenuItemRole || role == kAXMenuBarRole { return nil }
                if role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole {
                    return nil
                }
                if role == kAXWindowRole {
                    guard CFEqual(node, window) else { return nil }
                    reachedWindow = true
                    break
                }
                if depth == 0 && !["AXWebArea", "AXLink", kAXGroupRole, kAXButtonRole, "AXSVGRoot", "AXCanvas"].contains(role) {
                    canSearch = false
                }
                if [kAXStaticTextRole, kAXToolbarRole].contains(role) { canSearch = false }
                if role == "AXWebArea" {
                    inWebPage = true
                    if depth == 0 { barePage = true }
                }
                if depth == 0, canSearch, image == nil,
                   [kAXGroupRole, kAXButtonRole, "AXLink", "AXCanvas"].contains(role),
                   let rect = frame(node), rect.contains(point) { container = rect }
                if role == kAXImageRole, image == nil { image = frame(node) }
                // 网页常用一个按钮或链接包住图片，命中测试会返回外层按钮。
                if depth == 0, [kAXButtonRole, "AXLink", kAXGroupRole].contains(role) {
                    var count = 0
                    let status = AXUIElementGetAttributeValueCount(node, kAXChildrenAttribute as CFString, &count)
                    let counted = status == .success
                    leafButton = role == kAXButtonRole
                    leafControl = leafButton || role == kAXGroupRole
                    childless = (counted && count == 0) || (leafButton && status == .attributeUnsupported)
                    if canSearch, role == "AXLink", counted, let frame = container,
                       let title = value(node, kAXTitleAttribute) as? String,
                       WebIcon.isGraphicLink(title: title, childCount: count, size: frame.size) {
                        if title.isEmpty {
                            linkGraphic = graphicBounds(for: node, frame: frame)
                        } else {
                            // 紧邻的方形字体图标，AX 经常将分数坐标向外取整，导致多出一行相邻像素。
                            linkGraphic = WebIcon.glyphBounds(frame)
                        }
                    }
                    if counted, (1...8).contains(count), let children = value(node, kAXChildrenAttribute) as? [AXUIElement] {
                        let images = children.compactMap { child -> CGRect? in
                            AXUIElementSetMessagingTimeout(child, 0.08)
                            guard value(child, kAXRoleAttribute) as? String == kAXImageRole,
                                  let rect = frame(child), rect.contains(point) else { return nil }
                            return rect
                        }
                        guard images.count <= 1 else { return nil }
                        image = images.first
                    }
                }
                if role == kAXScrollAreaRole || role == "AXWebArea", let area = frame(node) {
                    viewport = viewport?.intersection(area) ?? area
                }
                guard let parent = element(node, kAXParentAttribute) else { break }
                node = parent
            }
            if !reachedWindow, let owner = element(leaf, kAXWindowAttribute) {
                guard CFEqual(owner, window) else { return nil }
                reachedWindow = true
            }
            if source != .foreground {
                guard reachedWindow, expectedWindow != nil, !right else { return nil }
                if !inWebPage || viewport == nil {
                    guard source == .retarget, image != nil else { return nil }
                }
            }
            // 原生纯图片按钮和自绘控件有时没有 AXImage。只在无子项、无标题且边界明确时
            // 对这一个控件做局部验证，不从一个窗口、聊天列表或工具栏中任意找图。
            if image == nil, canSearch, reachedWindow, !inWebPage, source == .foreground,
               leafControl, childless, let container,
               let candidate = WebPicture.candidate(container, at: point, in: bounds.intersection(viewport ?? bounds)),
               (value(leaf, kAXTitleAttribute) as? String ?? "").isEmpty {
                visualSearch = ImageHit(rect: candidate.insetBy(dx: -3, dy: -3), window: bounds, kind: .controlPicture(candidate))
            }
            if image == nil, canSearch, inWebPage, reachedWindow, let viewport {
                if let linkGraphic, linkGraphic == linkGraphic.integral, linkGraphic.contains(point),
                   bounds.contains(linkGraphic), viewport.contains(linkGraphic) {
                    visualSearch = ImageHit(rect: linkGraphic, window: bounds, kind: .linkGraphic)
                } else if let container, !leafButton || childless,
                          let candidate = WebPicture.candidate(container, at: point, in: bounds.intersection(viewport)) {
                    visualSearch = ImageHit(rect: candidate.insetBy(dx: -3, dy: -3), window: bounds, kind: .webPicture(candidate))
                } else if searchBarePage, barePage,
                          let area = WebPicture.searchArea(at: point, in: bounds.intersection(viewport)) {
                    visualSearch = ImageHit(rect: area, window: bounds, kind: .isolatedPhoto)
                } else if let area = WebIcon.searchArea(at: point, in: bounds, viewport: viewport) {
                    visualSearch = ImageHit(rect: area, window: bounds, kind: barePage ? .pageIcon : .colorIcon)
                }
            }
            guard let image, image.contains(probe) else { return nil }
            return bounded(image, at: point, in: bounds, viewport: viewport)
        }
        if let hit { return hit }
        guard right else { return visualSearch }
        // 菜单完整盖住落点时，直接从已核实的原窗口找包含原点的唯一图片。
        // 只读角色、几何与可见子节点，不调用菜单命令，不访问聊天内容。
        var remaining = 72
        var candidates: [CGRect] = []
        func visit(_ node: AXUIElement, depth: Int, clip: CGRect) -> Bool {
            guard depth <= 14, remaining > 0, ProcessInfo.processInfo.systemUptime < deadline else { return false }
            remaining -= 1
            AXUIElementSetMessagingTimeout(node, 0.04)
            guard let role = value(node, kAXRoleAttribute) as? String else { return false }
            if role == kAXMenuRole || role == kAXMenuItemRole || role == kAXMenuBarRole { return true }
            var visible = clip
            if let rect = frame(node), !rect.isEmpty {
                guard rect.contains(point) else { return true }
                if role == kAXImageRole {
                    if let image = bounded(rect, at: point, in: bounds, viewport: clip) { candidates.append(image) }
                    return candidates.count <= 1
                }
                visible = visible.intersection(rect)
            }
            if [kAXStaticTextRole, kAXTextFieldRole, kAXImageRole].contains(role) { return true }
            for key in [kAXVisibleChildrenAttribute, kAXChildrenAttribute] {
                var count = 0
                guard AXUIElementGetAttributeValueCount(node, key as CFString, &count) == .success, count > 0 else { continue }
                guard count <= remaining, let children = value(node, key) as? [AXUIElement], children.count == count
                else { return false }
                for child in children where !visit(child, depth: depth + 1, clip: visible) { return false }
                break
            }
            return true
        }
        guard visit(window, depth: 0, clip: bounds), candidates.count == 1 else { return nil }
        return ImageHit(rect: candidates[0], window: bounds)
    }

    /// 右键弹出的菜单可能刚好遮住图片。只收包含原落点的同一个候选区域。
    static func search(at point: CGPoint, right: Bool, window: CGRect,
                       query: (CGPoint) -> CGRect?) -> ImageHit? {
        guard window.contains(point) else { return nil }
        func candidate(_ probe: CGPoint) -> ImageHit? {
            guard window.contains(probe), let frame = query(probe), frame.contains(probe),
                  let rect = bounded(frame, at: point, in: window, viewport: nil) else { return nil }
            return ImageHit(rect: rect, window: window)
        }
        if let direct = candidate(point) { return direct }
        guard right else { return nil }
        var match: ImageHit?
        for distance: CGFloat in [10, 56] {
            for (dx, dy) in [(-distance, 0), (distance, 0), (0, -distance), (0, distance)] {
                guard let hit = candidate(CGPoint(x: point.x + dx, y: point.y + dy)) else { continue }
                if let match, match != hit { return nil }
                match = hit
            }
        }
        return match
    }
}
