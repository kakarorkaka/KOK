// Test KoK's own locator with a generated fixture on a Mac with a graphical session.
// cat KoK/WebIcon.swift KoK/WebPicture.swift KoK/ImageHit.swift scripts/eval/image-selection.swift | swift -D KOK_LOCATOR -
// Only inspects its own generated AppKit and WebKit controls. No mouse movement or screen capture.
import AppKit
import WebKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                      reason: "Local image accessibility fixture")
let window = NSPanel(contentRect: CGRect(x: 50, y: 50, width: 840, height: 530),
                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
window.alphaValue = 0.05
window.isReleasedWhenClosed = false
window.isFloatingPanel = false
let content = window.contentView!
let fixture = NSImage(size: NSSize(width: 160, height: 100), flipped: false) { rect in
    NSGradient(starting: NSColor(calibratedRed: 0.1, green: 0.21, blue: 0.44, alpha: 1),
               ending: NSColor(calibratedRed: 0.05, green: 0.67, blue: 0.86, alpha: 1))!.draw(in: rect, angle: 30)
    NSColor.yellow.setFill()
    NSBezierPath(ovalIn: rect.insetBy(dx: 30, dy: 12)).fill()
    return true
}
let image = NSImageView(frame: NSRect(x: 20, y: 395, width: 160, height: 100))
image.image = fixture
image.setAccessibilityLabel("test")
content.addSubview(image)

let button = NSButton(frame: NSRect(x: 225, y: 395, width: 160, height: 100))
button.image = fixture
button.imagePosition = .imageOnly
button.isBordered = false
content.addSubview(button)
let textButton = NSButton(title: "Confirm", target: nil, action: nil)
textButton.frame = NSRect(x: 440, y: 395, width: 160, height: 100)
content.addSubview(textButton)
let editor = NSTextField(string:"No attachment")
editor.frame = NSRect(x: 650, y: 395, width: 160, height: 100)
content.addSubview(editor)
let config = WKWebViewConfiguration()
config.websiteDataStore = .nonPersistent()
let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 840, height: 370), configuration: config)
content.addSubview(web)
let data = NSBitmapImageRep(data: fixture.tiffRepresentation!)!.representation(using: .png, properties: [:])!
let url = "data:image/png;base64,\(data.base64EncodedString())"
let html = """
<html><head><meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
<style>*{margin:0;border:0;padding:0} button{background:transparent} body{display:grid;grid-template-columns: repeat(4,160px);grid-auto-rows:100px;gap:40px;padding:20px}
img,canvas,button,div,a{width:160px;height:100px;display:block;position:relative}
</style></head><body>
<img alt="poster" src="\(url)">
<a href="#x"><img alt="linked" src="\(url)"></a>
<button><img alt="button" src="\(url)"></button>
<div style="background:center/cover url(\(url))"></div>
<canvas width="160" height="100"></canvas>
<div role="img" aria-label="graphic" style="background-image:url(\(url))"></div>
<div><img alt="covered" src="\(url)"><button style="position:absolute;left:0;top:0;background:transparent">overlay</button></div>
<img alt="" src="\(url)">
<script>let c=document.querySelector('canvas').getContext('2d'),poster=document.querySelector('img');
poster.decode().then(()=>c.drawImage(poster,0,0,160,100))</script>
</body></html>
"""
window.orderBack(nil)
web.loadHTMLString(html, baseURL: nil)

let screenTop = NSScreen.screens[0].frame.height
let cases = ["NSImageView", "NSButton", "img", "a>img", "button>img", "background", "canvas",
             "role=img", "button over img", "img alt=empty"]
let points = cases.indices.map { i in
    let x = i < 2 ? [100, 305][i] : 100 + ((i - 2) % 4) * 200
    let y = i < 2 ? 445 : 300 - ((i - 2) / 4) * 140
    let p = window.convertPoint(toScreen: CGPoint(x: x, y: y))
    return CGPoint(x: p.x, y: screenTop - p.y)
}
let anchor = points[2]
let patch = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                    backing: .buffered, defer: false)
patch.level = window.level
patch.alphaValue = window.alphaValue
patch.isReleasedWhenClosed = false
let menu = NSButton(title: "Copy image", target: nil, action: nil)
patch.contentView = menu

func showCover(left: CGFloat, width: CGFloat) {
    // A separate synthetic window in the same app. No real context menu or user events.
    let height: CGFloat = left < -60 ? 160 : 70
    let rect = CGRect(x: anchor.x + left, y: screenTop - anchor.y - height / 2, width: width, height: height)
    patch.setFrame(rect, display: true)
    patch.order(.above, relativeTo: window.windowNumber)
}

struct Hit {
    let role: String
    let rect: CGRect?
    func containsImage(at p: CGPoint) -> Bool {
        guard role == kAXImageRole, let rect, rect.width >= 48, rect.height >= 48 else { return false }
        return rect.contains(p)
    }
}

let source = AXUIElementCreateApplication(getpid())
func hit(_ p: CGPoint, dx: CGFloat = 0) -> Hit {
    var node: AXUIElement?
    let status = AXUIElementCopyElementAtPosition(source, Float(p.x + dx), Float(p.y), &node)
    guard status == .success, let node else { return Hit(role: "error \(status.rawValue)", rect: nil) }
    var role: CFTypeRef?
    AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &role)
    var pos: CFTypeRef?
    var size: CFTypeRef?
    var origin = CGPoint.zero
    var dimensions = CGSize.zero
    AXUIElementCopyAttributeValue(node, kAXPositionAttribute as CFString, &pos)
    AXUIElementCopyAttributeValue(node, kAXSizeAttribute as CFString, &size)
    let name = role as? String ?? "unknown"
    guard let pos, let size, CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
          AXValueGetValue(pos as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &dimensions)
    else { return Hit(role: name, rect: nil) }
    return Hit(role: name, rect: CGRect(origin: origin, size: dimensions))
}

#if KOK_LOCATOR
// The nonactivating fixture has no focused window. Supply its own AX window.
func locate(_ p: CGPoint, right: Bool, fixture: AXUIElement) -> Bool {
    ImageHit.locate(pid: getpid(), point: p, right: right, in: fixture) != nil
}
#endif

func probeOffsets(_ label: String, point: CGPoint) {
    let probes = [CGFloat(0), -10, 10].map { hit(point, dx: $0) }
    guard !probes.contains(where: { $0.role.hasPrefix("error") || $0.role == "unknown" }) else {
        print(label, "No reliable AX response", probes.map(\.role))
        exit(5)
    }
    print(label, probes.map(\.role).joined(separator: "/"), "contains original point:", probes.contains { $0.containsImage(at: point) })
}

// RunLoop must be free to service AX and the WebKit content process.
DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1) {
    AXUIElementSetMessagingTimeout(source, 0.35)
    for _ in 0..<10 {
        if hit(anchor).containsImage(at: anchor) { break }
        Thread.sleep(forTimeInterval: 0.1)
    }
    guard hit(anchor).containsImage(at: anchor) else {
        print("Fixture unavailable. Check that the Mac has an active graphical session.")
        exit(1)
    }
    #if KOK_LOCATOR
    var windows: CFTypeRef?
    AXUIElementCopyAttributeValue(source, kAXWindowsAttribute as CFString, &windows)
    guard let fixture = (windows as? [AXUIElement])?.first else { exit(7) }
    let id = DispatchQueue.main.sync { CGWindowID(window.windowNumber) }
    guard let bounds = ImageHit.bounds(of: id, pid: getpid()) else { print("Missing original window"); exit(8) }
    guard let original = ImageHit.locate(pid: getpid(), point: anchor, right: false,
                                         expectedWindow: bounds) else { print("Cannot locate original image"); exit(9) }
    print("Verified original frame", ImageHit.sameWindow(original.window, bounds))

    // Use this process's own rendering, even if no Screen Recording permission is available.
    let ready = DispatchSemaphore(value: 0)
    var webPixels: CGImage?
    DispatchQueue.main.async {
        web.takeSnapshot(with: nil) { picture, _ in
            webPixels = picture?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            ready.signal()
        }
    }
    guard ready.wait(timeout: .now()+3) == .success, let page = webPixels else { exit(12) }
    let native: CGImage = DispatchQueue.main.sync {
        let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
        content.cacheDisplay(in: content.bounds, to: bitmap)
        return bitmap.cgImage!
    }
    func resolve(_ p: CGPoint, require: ImageHit.Source = .foreground) -> CGRect? {
        let isWeb = p.y >= bounds.maxY - 370
        let picture = isWeb ? page : native
        let scale = CGFloat(picture.width) / bounds.width
        let y = isWeb ? bounds.maxY - 370 : bounds.minY
        for attempt in 0...2 {
            guard let hit = ImageHit.locate(pid: getpid(), point: p, right: false, in: fixture,
                expectedWindow: bounds, allowVisualSearch: attempt > 0, source: require, searchBarePage: attempt > 1)
                else { continue }
            let region = hit.rect.offsetBy(dx: -bounds.minX, dy: -y)
                .applying(CGAffineTransform(scaleX: scale, y: scale))
            guard let bitmap = picture.cropping(to: region) else { continue }
            if let result = hit.selectedImage(bitmap, in: hit.rect, at: p) { return result.rect }
        }
        return nil
    }
    var failures = 0
    for (index, center) in points.enumerated() {
        var matches = 0
        for dx: CGFloat in [-44, 0, 44] {
            let cursor = CGPoint(x: center.x+dx,y:center.y)
            let result = resolve(cursor)
            let expected = CGRect(x:center.x-80,y:center.y-50,width:160,height:100)
            if let result, ImageHit.sameWindow(result,expected), result.contains(cursor) { matches += 1 }
            else { print("MISS",cases[index],dx,result as Any) }
        }
        failures += 3-matches
        print("CROP",cases[index],matches,"/ 3")
    }
    let negatives = [CGPoint(x:bounds.minX+520,y:points[0].y), CGPoint(x:bounds.minX+700,y:points[0].y),
                     CGPoint(x:anchor.x+85, y:anchor.y), CGPoint(x:anchor.x+95,y:anchor.y+70)]
    for p in negatives where resolve(p) != nil { print("Unexpected image",p); failures += 1 }
    if resolve(points[0],require:.externalWeb) != nil || resolve(points[1],require:.retarget) != nil ||
       resolve(points[0],require:.retarget) == nil { print("Unexpected external window access"); failures += 1 }
    print("Visual failures", failures)
    #endif
    for i in cases.indices {
        let p = points[i]
        let visits = (0..<10).map { _ in hit(p) }
        print(cases[i], Set(visits.map(\.role)).sorted().joined(separator: ","),
              visits.filter { $0.containsImage(at: p) }.count, "/ 10")
        #if KOK_LOCATOR
        print("  AX-only hover", locate(p, right: false, fixture: fixture),
              "right", locate(p, right: true, fixture: fixture))
        #endif
    }
    probeOffsets("clear", point: anchor)
    probeOffsets("outside right edge by 5 pt", point: CGPoint(x: anchor.x + 85, y: anchor.y))
    #if KOK_LOCATOR
    print("KoK outside", locate(CGPoint(x: anchor.x + 85, y: anchor.y), right: true, fixture: fixture))
    #endif
    for offset in [-4, -40, -90] {
        DispatchQueue.main.sync { showCover(left: CGFloat(offset), width: 190) }
        Thread.sleep(forTimeInterval: 0.15)
        probeOffsets("cover left edge \(offset) pt from center", point: anchor)
        #if KOK_LOCATOR
        print("  KoK covered hover", locate(anchor, right: false, fixture: fixture),
              "right", locate(anchor, right: true, fixture: fixture))
        let found = ImageHit.locate(pid: getpid(), point: anchor, right: true, expectedWindow: bounds)
        print("  KoK window fallback", found == original)
        guard found == original else { exit(10) }
        #endif
    }
    DispatchQueue.main.sync { patch.orderOut(nil) }
    Thread.sleep(forTimeInterval: 0.15)
    probeOffsets("cover removed", point: anchor)

    // A carousel can replace its pixels without changing the exposed geometry.
    // Mutate only the in-memory fixture. The source URL of a real page is never examined.
    let before = hit(anchor)
    for color in ["green", "red"] {
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            web.evaluateJavaScript("""
                (() => {
                    const c=document.querySelector("canvas"), i=document.querySelector("img");
                    const context=c.getContext('2d'), old=i.src;
                    context.fillStyle='\(color)';
                    context.fillRect(0,0,c.width,c.height);
                    i.src=c.toDataURL();
                    return old!==i.src;
                })()
                """) { changed, error in
                    guard error == nil, changed as? Bool == true else { exit(4) }
                    done.signal()
                }
        }
        guard done.wait(timeout: .now() + 2) == .success else { exit(3) }
        Thread.sleep(forTimeInterval: 0.2)
        let after = hit(anchor)
        guard before.containsImage(at: anchor), after.containsImage(at: anchor), before.rect == after.rect else {
            print("Cannot verify carousel frame", before.role, after.role)
            exit(6)
        }
        print("carousel replacement", color, before.role, after.role, "same frame:", before.rect == after.rect)
        #if KOK_LOCATOR
        let current = ImageHit.locate(pid: getpid(), point: anchor, right: false, expectedWindow: bounds)
        print("  KoK same-window hover", current == original)
        guard current == original else { exit(11) }
        #endif
    }
    #if KOK_LOCATOR
    guard failures == 0 else { exit(13) }
    #endif
    DispatchQueue.main.async {
        ProcessInfo.processInfo.endActivity(activity)
        window.orderOut(nil)
        app.terminate(nil)
    }
}
DispatchQueue.main.asyncAfter(deadline: .now() + 20) { print("Timed out"); exit(2) }
app.run()
