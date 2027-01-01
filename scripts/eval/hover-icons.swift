// cat KoK/WebIcon.swift KoK/WebPicture.swift KoK/ImageHit.swift scripts/eval/hover-icons.swift | swift -
// AX and snapshot queries are limited to this process's in-memory WebKit fixture.
import AppKit
import WebKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let activity = ProcessInfo.processInfo.beginActivity(
    options: [.userInitiatedAllowingIdleSystemSleep],
    reason: "KoK local web icon fixture")
let window = NSPanel(
    contentRect: CGRect(x: 50, y: 50, width: 800, height: 600),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
window.alphaValue = 0.05
window.isReleasedWhenClosed = false
window.isFloatingPanel = false
let config = WKWebViewConfiguration()
config.websiteDataStore = .nonPersistent()
let web = WKWebView(frame: window.contentView!.bounds, configuration: config)
window.contentView!.addSubview(web)
let logo: Data
if let path = ProcessInfo.processInfo.environment["KOK_ICON_FILE"] {
    logo = try Data(contentsOf: URL(fileURLWithPath: path))
} else {
    let drawing = NSImage(size: NSSize(width: 36, height: 36), flipped: false) { rect in
        NSColor.white.setFill()
        rect.fill()
        NSGradient(starting: .systemPurple, ending: .systemBlue)!.draw(
            in: NSBezierPath(roundedRect: rect.insetBy(dx: 4, dy: 4), xRadius: 6, yRadius: 6), angle: 45)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: rect.insetBy(dx: 12, dy: 12)).fill()
        return true
    }
    logo = NSBitmapImageRep(data: drawing.tiffRepresentation!)!.representation(using: .png, properties: [:])!
}
let url = "data:image/png;base64,\(logo.base64EncodedString())"
let svg = "<rect width='36' height='36' rx='8' fill='#a232d8'/><circle cx='18' cy='18' r='11' fill='#489cea'/>"
let grid = """
    <svg aria-hidden='true' viewBox='0 0 36 36' fill='none' stroke='#435269' stroke-width='2'>
    <rect x='3' y='3' width='14' height='14' rx='3'/><rect x='19' y='3' width='14' height='14' rx='3'/>
    <rect x='3' y='19' width='14' height='14' rx='3'/><rect x='19' y='19' width='14' height='14' rx='3'/>
    </svg>
    """
let samples: [(String, String)] = [
    ("36px", "<img alt='Brand' src='\(url)'><b>Brand</b>"),
    ("28px", "<img alt='Brand' width='28' height='28' src='\(url)'>"),
    ("16px", "<img alt='Small' width='16' height='16' src='\(url)'>"),
    ("spacer", "<img alt='Space' width='4' height='4' src='\(url)'>"),
    ("link", "<a href='#'><img alt='Icon' src='\(url)'><b>Brand</b></a>"),
    ("button", "<button><img alt='Icon' src='\(url)'></button>"),
    ("classed bg", "<div class='bg' role='img' aria-label='Logo'></div>"),
    ("labeled SVG", "<svg role='img' aria-label='Info'>\(svg)</svg>"),
    ("empty alt", "<img alt='' src='\(url)'><b>Brand</b>"),
    ("css bg", "<div class='bg'></div><b>Brand</b>"),
    ("hidden SVG", "<svg aria-hidden='true'>\(svg)</svg><b>Brand</b>"),
    ("bare SVG", "<svg>\(svg)</svg><b>Brand</b>"),
    ("link bg", "<a href='#'><div class='bg'></div><b>Brand</b></a>"),
    ("button bg", "<button aria-label='Logo' class='bg'></button>"),
    ("plain text", "<b>About Us</b>"),
    ("text button", "<button>OK</button>"),
    ("editor", "<input type='text' value='abc'>"),
    ("empty", ""),
    ("plain key", "<button style='background:#036aff;color:white'>K</button>"),
    ("next to logo", "<img alt='Brand' src='\(url)'><b>Brand</b>"),
    ("line icon", "\(grid)<b>Home</b>"),
    ("text character", "<b style='font-size:32px'>图</b>"),
    ("gray button", "<button style='font-size:25px'>◎</button>"),
    ("plain block", "<div style='background:#444;width:32px;height:32px'></div>"),
]
let html = """
    <!doctype html><meta http-equiv='Content-Security-Policy' content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
    <style>*{box-sizing:border-box;margin:0;padding:0;border:0}body{display:grid;grid-template-columns:repeat(4,200px);background:white;color:#111}
    section,a{display:flex;align-items:center;gap:12px}section{height:100px;padding-left:24px}
    img:not([width]),svg,button,.bg{width:36px;height:36px;display:block}
    button{background:white}b{font:bold 18px system-ui}input{border:1px solid #ccc;width:120px;height:36px}
    .bg{background:center/contain no-repeat url('\(url)')} </style>
    \(samples.map{"<section>\($0.1)</section>"}.joined())
    """
window.orderBack(nil)
web.loadHTMLString(html, baseURL: nil)
let screenTop = NSScreen.screens[0].frame.maxY
let origin = window.convertPoint(toScreen: CGPoint(x: 0, y: 600))
let offset = CGPoint(x: origin.x, y: screenTop - origin.y)
let id = CGWindowID(window.windowNumber)
let source = AXUIElementCreateApplication(getpid())
func role(at point: CGPoint) -> String {
    var node: AXUIElement?
    AXUIElementCopyElementAtPosition(source, Float(point.x), Float(point.y), &node)
    guard let node else { return "unavailable" }
    var role: CFTypeRef?
    AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &role)
    return role as? String ?? "unavailable"
}

func evaluate(_ page: CGImage) {
    let scale = CGFloat(page.width) / 800
    print("WebKit fixture scale", scale)
    guard let frame = ImageHit.bounds(of: id, pid: getpid()) else { exit(4) }
    var failures = 0
    for index in samples.indices {
        let cx = [1: 38, 2: 32, 3: 26, 19: 77][index] ?? 42
        let point = CGPoint(x: offset.x + CGFloat(index % 4 * 200 + cx), y: offset.y + CGFloat(index / 4 * 100 + 50))
        let expectedSide = CGFloat([1: 28, 2: 16][index] ?? 36)
        let expected = CGRect(
            x: point.x - expectedSide / 2, y: point.y - expectedSide / 2,
            width: expectedSide, height: expectedSide)
        let positive = (index < 14 && index != 3) || index == 20
        var hit = ImageHit.locate(pid: getpid(), point: point, right: false, expectedWindow: frame)
        let initial = hit != nil
        if hit == nil {
            Thread.sleep(forTimeInterval: 0.08)
            hit = ImageHit.locate(
                pid: getpid(), point: point, right: false,
                expectedWindow: frame, allowVisualSearch: true)
        }
        var selected: CGRect?
        if let hit {
            let pixels = hit.rect.offsetBy(dx: -offset.x, dy: -offset.y)
                .applying(CGAffineTransform(scaleX: scale, y: scale))
            guard let bitmap = page.cropping(to: pixels) else { exit(6) }
            let result = hit.selectedImage(bitmap, in: hit.rect, at: point)
            selected = result?.rect
            if let path = ProcessInfo.processInfo.environment["KOK_ICON_OUTPUT"], let result {
                let bytes = NSBitmapImageRep(cgImage: result.image).representation(using: .png, properties: [:])!
                try! bytes.write(to: URL(fileURLWithPath: path).appendingPathComponent("icon-\(index).png"))
            }
        }
        let exact =
            selected.map {
                expected.contains($0) && $0.contains(point) && min($0.width, $0.height) >= expectedSide * 0.65
            } ?? false
        let passed = positive ? exact : selected == nil
        if !passed { failures += 1 }
        print(
            passed ? "PASS" : "FAIL", index, samples[index].0, role(at: point),
            initial ? "direct" : (hit?.isVisualSearch == true ? "local" : "retry"),
            selected.map { String(describing: $0.size) } ?? "-")
    }
    guard failures == 0 else { exit(7) }
    DispatchQueue.main.async {
        ProcessInfo.processInfo.endActivity(activity)
        window.orderOut(nil)
        app.terminate(nil)
    }
}
DispatchQueue.main.asyncAfter(deadline: .now() + 1.25) {
    web.takeSnapshot(with: nil) { picture, error in
        guard let page = picture?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { exit(3) }
        DispatchQueue.global(qos: .userInitiated).async { evaluate(page) }
    }
}
DispatchQueue.main.asyncAfter(deadline: .now() + 15) { exit(5) }
app.run()
