// swift scripts/render-demo.swift build/showcase
// Compose local, synthetic XCTest renders. No desktop capture or remote requests.
import AppKit
import Foundation

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let frames: [(name: String, seconds: Double, caption: String)] = [
    ("translation", 4, "选中文字，按 ⌘2 翻译"),
    ("question-0", 1.3, "带着原文和译文追问"),
    ("question-4", 0.35, "带着原文和译文追问"),
    ("question-8", 0.35, "带着原文和译文追问"),
    ("question-16", 1.5, "按回车发送"),
    ("ask", 4.5, "结合原文，读懂这句话")
]
let rect = NSRect(x: 0, y: 0, width: 1280, height: 800)
let ink = NSColor(srgbRed: 0.15, green: 0.145, blue: 0.13, alpha: 1)
var manifest = "ffconcat version 1.0\n"
for (index, step) in frames.enumerated() {
    let url = folder.appendingPathComponent(step.name + ".png")
    guard let panel = NSImage(contentsOf: url),
          let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1280, pixelsHigh: 800,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: canvas) else { fatalError("Missing preview: \(url)") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    NSColor(srgbRed: 0.945, green: 0.936, blue: 0.914, alpha: 1).setFill()
    rect.fill()
    let caption = NSAttributedString(string: step.caption, attributes: [
        .font: NSFont.systemFont(ofSize: 29, weight: .medium), .foregroundColor: ink])
    caption.draw(at: NSPoint(x: (rect.width - caption.size().width)/2, y: 38))
    let size = panel.size.width / panel.size.height > 1.5
        ? NSSize(width: 816, height: 408) : NSSize(width: 736, height: 672)
    let frame = NSRect(x: (rect.width-size.width)/2, y: 440-size.height/2, width: size.width, height: size.height)
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -8)
    shadow.shadowBlurRadius = 20
    shadow.shadowColor = ink.withAlphaComponent(0.19)
    shadow.set()
    panel.draw(in: frame)
    NSGraphicsContext.restoreGraphicsState()
    let name = "step-\(index).png"
    try canvas.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
    manifest += "file '\(name)'\nduration \(step.seconds)\n"
}
manifest += "file 'step-\(frames.count - 1).png'\n"
try manifest.write(to: folder.appendingPathComponent("demo.ffconcat"), atomically: true, encoding: .utf8)
