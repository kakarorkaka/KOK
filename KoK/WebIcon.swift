import CoreGraphics

/// 仅供没有图片节点的网页使用。搜索区域只留在本机，返回值必须是独立的小图标。
nonisolated enum WebIcon {
    private static let side: CGFloat = 120

    /// 网页图标字体常用 Unicode 私用区。无标题、无子节点的短链接也可能是纯图片标志。
    static func isGraphicLink(title: String, childCount: Int, size: CGSize) -> Bool {
        let w = size.width
        let h = size.height
        guard (16...240).contains(w), (16...84).contains(h), max(w, h) <= 4 * min(w, h) else { return false }
        if title.isEmpty { return childCount == 0 && h >= 24 && w >= 24 }
        return childCount <= 1 && max(w, h) <= 72 && max(w, h) <= min(w, h) * 1.3 && title.unicodeScalars.count == 1
            && title.unicodeScalars.first?.properties.generalCategory == .privateUse
    }

    static func glyphBounds(_ rect: CGRect) -> CGRect {
        guard abs(rect.width - rect.height) == 1 else { return rect }
        let side = min(rect.width, rect.height)
        return CGRect(origin: rect.origin, size: CGSize(width: side, height: side))
    }

    /// 空链接必须确有跨越按钮主要区域的可见图形，纯底色和小字按钮不取。
    static func hasGraphic(_ image: CGImage) -> Bool {
        guard
            let ctx = CGContext(
                data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        guard let data = ctx.data else { return false }
        return withExtendedLifetime(ctx) {
            let pixels = data.assumingMemoryBound(to: UInt8.self)
            var rows = 0
            var columns = 0
            for i in 1...30 {
                func varied(_ start: Int, _ stride: Int) -> Bool {
                    for j in 2...30 {
                        for channel in 0..<3
                        where abs(Int(pixels[4 * start + channel]) - Int(pixels[4 * (start + j * stride) + channel]))
                            > 64
                        {
                            return true
                        }
                    }
                    return false
                }
                if varied(32 * i, 1) { rows += 1 }
                if varied(i, 32) { columns += 1 }
            }
            return rows >= 14 && columns >= 14
        }
    }

    static func searchArea(at point: CGPoint, in window: CGRect, viewport: CGRect) -> CGRect? {
        let square = CGRect(x: floor(point.x) - side / 2, y: floor(point.y) - side / 2, width: side, height: side)
        let area = square.intersection(window).intersection(viewport)
        guard area.contains(point), area.width >= 18, area.height >= 18 else { return nil }
        return CGRect(
            x: ceil(area.minX), y: ceil(area.minY),
            width: floor(area.maxX) - ceil(area.minX), height: floor(area.maxY) - ceil(area.minY))
    }

    /// 在每点一个样本的网格上找连通色块，再从原分辨率位图裁切。坐标原点均为左上角。
    static func crop(
        _ image: CGImage, in area: CGRect, at point: CGPoint,
        allowLineArt: Bool = false
    ) -> (image: CGImage, rect: CGRect)? {
        guard area.contains(point), area.width >= 18, area.height >= 18,
            area.width <= side, area.height <= side, area == area.integral
        else { return nil }
        let w = Int(area.width)
        let h = Int(area.height)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let local = CGPoint(x: point.x - area.minX, y: point.y - area.minY)
        let rgba = data.assumingMemoryBound(to: UInt8.self)
        let match: CGRect? = withExtendedLifetime(ctx) {
            if let colored = locate(rgba, width: w, height: h, at: local) { return colored }
            // 只有直接命中网页空白层才试线条图。单色字符和按钮没有可靠的视觉区分。
            return allowLineArt ? lineIcon(rgba, width: w, height: h, at: local) : nil
        }
        guard let rect = match else { return nil }
        let pixels = rect.applying(
            CGAffineTransform(
                scaleX: CGFloat(image.width) / area.width,
                y: CGFloat(image.height) / area.height)
        ).integral
        guard let result = image.cropping(to: pixels) else { return nil }
        return (result, rect.offsetBy(dx: area.minX, dy: area.minY))
    }

    private static func locate(_ rgba: UnsafePointer<UInt8>, width w: Int, height h: Int, at point: CGPoint) -> CGRect?
    {
        var colored = [Bool](repeating: false, count: w * h)
        var chroma = [SIMD3<Float>](repeating: .zero, count: w * h)
        for i in colored.indices {
            let r = Int(rgba[i * 4])
            let g = Int(rgba[i * 4 + 1])
            let b = Int(rgba[i * 4 + 2])
            let low = min(r, g, b)
            let high = max(r, g, b)
            guard rgba[i * 4 + 3] >= 230, high >= 72, high - low >= 44 else { continue }
            colored[i] = true
            // 消除亮度差。单色按钮的抗锯齿边缘不算另一种颜色。
            chroma[i] = SIMD3(Float(r - low), Float(g - low), Float(b - low)) / Float(high - low)
        }

        var candidate: CGRect?
        var queue = [Int]()
        for start in colored.indices where colored[start] {
            queue.removeAll(keepingCapacity: true)
            queue.append(start)
            colored[start] = false
            var left = start % w
            var right = left
            var top = start / w
            var bottom = top
            var sum = SIMD3<Float>.zero
            var squares: Float = 0
            var index = 0
            while index < queue.count {
                let i = queue[index]
                index += 1
                let x = i % w
                let y = i / w
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
                sum += chroma[i]
                squares += (chroma[i] * chroma[i]).sum()
                for ny in max(0, y - 1)...min(h - 1, y + 1) {
                    for nx in max(0, x - 1)...min(w - 1, x + 1) {
                        let neighbor = ny * w + nx
                        if colored[neighbor] {
                            colored[neighbor] = false
                            queue.append(neighbor)
                        }
                    }
                }
            }
            let width = right - left + 1
            let height = bottom - top + 1
            let rect = CGRect(x: left, y: top, width: width, height: height)
            guard rect.contains(point), (12...64).contains(min(width, height)), max(width, height) <= 64,
                max(width, height) * 2 <= min(width, height) * 3,
                queue.count * 100 >= width * height * 38,
                left >= 2, top >= 2, right + 2 < w, bottom + 2 < h
            else { continue }
            let count = Float(queue.count)
            let mean = sum / count
            guard squares / count - (mean * mean).sum() > 0.045 else { continue }
            // 只接受四周留白的独立图形。靠近正文、延伸出取样区或彼此相连时放弃。
            let background = (top - 2) * w + left - 2
            for y in (top - 2)...(bottom + 2) {
                for x in (left - 2)...(right + 2) where x < left || x > right || y < top || y > bottom {
                    let i = y * w + x
                    guard chroma[i] == .zero, rgba[i * 4 + 3] >= 230 else { return nil }
                    for channel in 0..<3 {
                        if abs(Int(rgba[i * 4 + channel]) - Int(rgba[background * 4 + channel])) > 45 { return nil }
                    }
                }
            }
            guard candidate == nil else { return nil }
            candidate = rect
        }
        return candidate
    }

    /// 未声明图片角色的线条图标需要大面积纯色底、独立轮廓和四边留白。
    private static func lineIcon(_ rgba: UnsafePointer<UInt8>, width w: Int, height h: Int, at p: CGPoint)
        -> CGRect?
    {
        var histogram = [Int](repeating: 0, count: 32)
        var gray = [Int](repeating: -1, count: w * h)
        for i in gray.indices {
            let r = Int(rgba[i * 4])
            let g = Int(rgba[i * 4 + 1])
            let b = Int(rgba[i * 4 + 2])
            guard rgba[i * 4 + 3] > 240, max(r, g, b) - min(r, g, b) < 44 else { continue }
            gray[i] = (r + g + b) / 3
            histogram[gray[i] / 8] += 1
        }
        guard let peak = histogram.indices.max(by: { histogram[$0] < histogram[$1] }),
            histogram[peak] * 100 > w * h * 55
        else { return nil }
        let background = peak * 8 + 4
        func ink(_ i: Int) -> Bool { gray[i] >= 0 && abs(gray[i] - background) >= 55 }
        let px = Int(p.x)
        let py = Int(p.y)
        var seed: Int?
        var nearest = 121
        for y in max(0, py - 10)...min(h - 1, py + 10) {
            for x in max(0, px - 10)...min(w - 1, px + 10) where ink(y * w + x) {
                let distance = (x - px) * (x - px) + (y - py) * (y - py)
                if distance < nearest {
                    nearest = distance
                    seed = y * w + x
                }
            }
        }
        guard let seed else { return nil }
        var queue = [seed]
        var seen = [Bool](repeating: false, count: w * h)
        seen[seed] = true
        var index = 0
        var left = seed % w
        var right = left
        var top = seed / w
        var bottom = top
        // 连接图形里间隔一两点的笔画。正文通常会连成宽条，超过上限即放弃。
        while index < queue.count {
            let i = queue[index]
            let x = i % w
            let y = i / w
            index += 1
            left = min(left, x)
            right = max(right, x)
            top = min(top, y)
            bottom = max(bottom, y)
            guard left >= 5, top >= 5, right + 5 < w, bottom + 5 < h, right - left < 40, bottom - top < 40 else {
                return nil
            }
            for ny in (y - 3)...(y + 3) {
                for nx in (x - 3)...(x + 3) {
                    let next = ny * w + nx
                    if !seen[next], ink(next) {
                        queue.append(next)
                        seen[next] = true
                    }
                }
            }
        }
        let width = right - left + 1
        let height = bottom - top + 1
        let rect = CGRect(x: left, y: top, width: width, height: height)
        guard rect.contains(p), min(width, height) >= 14, max(width, height) * 4 <= min(width, height) * 5,
            (12...58).contains(queue.count * 100 / (width * height))
        else { return nil }
        for y in (top - 5)...(bottom + 5) {
            for x in (left - 5)...(right + 5) {
                let i = y * w + x
                guard gray[i] >= 0, seen[i] || !ink(i) else { return nil }
            }
        }
        return rect
    }
}
