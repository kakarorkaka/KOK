import CoreGraphics

/// Chrome 常把空 alt 图片、背景图和覆盖层作为普通分组公开。
/// 分组只提供候选范围。必须有可见的图片边界，不能截取任意卡片或整个网页。
nonisolated enum WebPicture {
    static func candidate(_ frame: CGRect, at point: CGPoint, in viewport: CGRect) -> CGRect? {
        guard frame.contains(point), frame.width >= 72, frame.height >= 64,
            frame.width <= 1000, frame.height <= 800,
            max(frame.width, frame.height) <= min(frame.width, frame.height) * 4,
            frame.width * frame.height < viewport.width * viewport.height * 0.67
        else { return nil }
        let rect = CGRect(
            x: ceil(frame.minX), y: ceil(frame.minY),
            width: floor(frame.maxX) - ceil(frame.minX), height: floor(frame.maxY) - ceil(frame.minY))
        guard rect.contains(point), viewport.contains(rect.insetBy(dx: -3, dy: -3)) else { return nil }
        return rect
    }

    /// 网页只返回 AXWebArea 时没有可相信的元素范围。仅在前面的图标查找也失败后，
    /// 在一个有上限的局部区域查找四面都有独立边界的图片，绝不返回搜索区域本身。
    static func searchArea(at point: CGPoint, in viewport: CGRect) -> CGRect? {
        let area = CGRect(x: floor(point.x) - 224, y: floor(point.y) - 160, width: 448, height: 320)
            .intersection(viewport)
        guard area.contains(point), area.width >= 80, area.height >= 72,
            area.width * area.height < viewport.width * viewport.height * 0.60
        else { return nil }
        return CGRect(
            x: ceil(area.minX), y: ceil(area.minY), width: floor(area.maxX) - ceil(area.minX),
            height: floor(area.maxY) - ceil(area.minY))
    }

    static func isolatedPhoto(_ image: CGImage, area: CGRect, at point: CGPoint) -> (image: CGImage, rect: CGRect)? {
        guard area.contains(point), area == area.integral, (80...448).contains(area.width),
            (72...320).contains(area.height)
        else { return nil }
        let w = Int(area.width)
        let h = Int(area.height)
        guard
            let context = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = context.data else { return nil }
        return withExtendedLifetime(context) {
            let rgba = data.assumingMemoryBound(to: UInt8.self)
            let x = Int(point.x - area.minX)
            let y = Int(point.y - area.minY)
            func alike(_ a: Int, _ b: Int) -> Bool {
                for c in 0..<3 where abs(Int(rgba[a * 4 + c]) - Int(rgba[b * 4 + c])) > 14 { return false }
                return rgba[a * 4 + 3] > 240 && rgba[b * 4 + 3] > 240
            }
            // 从指针向四方找连续 4 点的平坦外沿，必须与内侧形成反差。
            func edge(_ origin: Int, _ limit: Int, _ delta: Int, _ offset: Int, _ pitch: Int) -> Int? {
                for i in stride(from: origin, to: limit, by: delta) {
                    let here = offset + i * pitch
                    let outside = here + delta * pitch
                    guard !alike(here, outside), (2...4).allSatisfy({ alike(outside, here + $0 * delta * pitch) })
                    else { continue }
                    // 图中物体的轮廓也可能突变。外侧须沿切线有足够长的连续底色。
                    let tangent = pitch == 1 ? w : 1
                    let center = pitch == 1 ? y : x
                    let length = pitch == 1 ? h : w
                    var run = 1
                    var contrast = 1
                    for sign in [-1, 1] {
                        for step in 1...64 {
                            let pos = center + sign * step
                            guard pos >= 0, pos < length, alike(outside, outside + sign * step * tangent) else { break }
                            run += 1
                            if !alike(outside, here + sign * step * tangent) { contrast += 1 }
                        }
                    }
                    if run >= 64, contrast >= 30 { return i }
                }
                return nil
            }
            guard x >= 4, y >= 4, x < w - 4, y < h - 4,
                let left = edge(x, 3, -1, y * w, 1), let right = edge(x, w - 4, 1, y * w, 1),
                let top = edge(y, 3, -1, x, w), let bottom = edge(y, h - 4, 1, x, w),
                right - left >= 71, bottom - top >= 63
            else { return nil }
            let background = (top - 2) * w + left - 2
            for col in (left - 2)...(right + 2) {
                guard alike(background, (top - 2) * w + col), alike(background, (bottom + 2) * w + col) else {
                    return nil
                }
            }
            for row in top...bottom {
                guard alike(background, row * w + left - 2), alike(background, row * w + right + 2) else { return nil }
            }
            let box = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
                .offsetBy(dx: area.minX, dy: area.minY)
            guard let candidate = candidate(box, at: point, in: area),
                let result = crop(image, area: area, at: point, candidate: candidate, allowIconFallback: false),
                result.rect == candidate
            else { return nil }
            return result
        }
    }

    /// 先核对图片边界，避免把照片中的局部色块当成图标。四周各多取三点只用于验证，不进入结果。
    static func crop(
        _ image: CGImage, area: CGRect, at point: CGPoint, candidate: CGRect,
        allowIconFallback: Bool = true
    ) -> (
        image: CGImage, rect: CGRect
    )? {
        guard area.contains(candidate.insetBy(dx: -3, dy: -3)), candidate.contains(point) else { return nil }
        let transform = CGAffineTransform(
            scaleX: CGFloat(image.width) / area.width, y: CGFloat(image.height) / area.height)
        func pixels(_ rect: CGRect) -> CGRect {
            rect.offsetBy(dx: -area.minX, dy: -area.minY).applying(transform).integral
        }
        if let patch = image.cropping(to: pixels(candidate.insetBy(dx: -3, dy: -3))),
            let local = photoRect(patch, width: Int(candidate.width), height: Int(candidate.height))
        {
            let photo = local.offsetBy(dx: candidate.minX, dy: candidate.minY)
            guard photo.contains(point), let result = image.cropping(to: pixels(photo)) else { return nil }
            return (result, photo)
        }
        guard allowIconFallback, let iconArea = WebIcon.searchArea(at: point, in: candidate, viewport: area),
            let bitmap = image.cropping(to: pixels(iconArea))
        else { return nil }
        return WebIcon.crop(bitmap, in: iconArea, at: point)
    }

    private static func photoRect(_ patch: CGImage, width: Int, height: Int) -> CGRect? {
        let w = width + 6
        let h = height + 6
        guard (72...1000).contains(width), (64...800).contains(height),
            let context = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(patch, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let buffer = context.data else { return nil }
        return withExtendedLifetime(context) {
            let rgba = buffer.assumingMemoryBound(to: UInt8.self)
            func distinct(_ a: Int, _ b: Int) -> Bool {
                for c in 0..<3 where abs(Int(rgba[a * 4 + c]) - Int(rgba[b * 4 + c])) > 22 { return true }
                return false
            }
            // 比较边界外和向内 5 点处，排除细线边框、文字和透明容器。
            var sides = [0, 0, 0, 0]
            for i in 0..<32 {
                let x = 3 + (i * 2 + 1) * width / 64
                let y = 3 + (i * 2 + 1) * height / 64
                if distinct(w + x, 8 * w + x) { sides[0] += 1 }
                if distinct((h - 2) * w + x, (h - 9) * w + x) { sides[1] += 1 }
                if distinct(y * w + 1, y * w + 8) { sides[2] += 1 }
                if distinct(y * w + w - 2, y * w + w - 9) { sides[3] += 1 }
            }
            let photo: CGRect
            if sides.min() ?? 0 >= 14, sides.reduce(0, +) >= 94 {
                photo = CGRect(x: 0, y: 0, width: width, height: height)
            } else {
                guard let inset = insetPhoto(width: width, height: height, distinct: distinct) else { return nil }
                photo = inset
            }
            let left = Int(photo.minX) + 3
            let top = Int(photo.minY) + 3
            var bins: [Int: Int] = [:]
            var rows = 0
            var columns = 0
            for a in 0..<24 {
                var variedRow = false
                var variedColumn = false
                for b in 0..<24 {
                    let x = left + (b * 2 + 1) * Int(photo.width) / 48
                    let y = top + (a * 2 + 1) * Int(photo.height) / 48
                    let pixel = y * w + x
                    if distinct(pixel, y * w + left + 5) { variedRow = true }
                    let column = left + (a * 2 + 1) * Int(photo.width) / 48
                    let row = top + (b * 2 + 1) * Int(photo.height) / 48
                    if distinct(row * w + column, (top + 5) * w + column) { variedColumn = true }
                    let r = Int(rgba[pixel * 4])
                    let g = Int(rgba[pixel * 4 + 1])
                    let b = Int(rgba[pixel * 4 + 2])
                    bins[(r / 16) * 256 + (g / 16) * 16 + b / 16, default: 0] += 1
                }
                if variedRow { rows += 1 }
                if variedColumn { columns += 1 }
            }
            guard bins.count >= 8, (bins.values.max() ?? 0) < 360, rows >= 7, columns >= 7 else { return nil }
            return photo
        }
    }

    /// 有些网页只公开整行的段落。寻找两侧同色留白之间的连续照片，排除图注、导航条和零散文字。
    private static func insetPhoto(width: Int, height: Int, distinct: (Int, Int) -> Bool) -> CGRect? {
        struct Row {
            let y: Int
            let left: Int
            let right: Int
        }
        var rows = [Row]()
        for y in 0..<height {
            let origin = (y + 3) * (width + 6) + 3
            let background = origin + 2
            guard !distinct(background, origin + width - 3) else { continue }
            var left = width
            var right = 0
            var count = 0
            for x in stride(from: 0, to: width, by: 4) where distinct(background, origin + x) {
                left = min(left, x)
                right = x
                count += 1
            }
            guard left >= 6, right < width - 6, right - left >= 68, count * 4 >= (right - left) * 2 / 3 else {
                continue
            }
            while left > 0 && distinct(background, origin + left - 1) { left -= 1 }
            while right < width - 1 && distinct(background, origin + right + 1) { right += 1 }
            rows.append(Row(y: y, left: left, right: right))
        }
        guard rows.count >= 54 else { return nil }
        // 两条竖边须反复出现在同一位置。内部纹理偶然接近底色时允许少量缺行。
        let left = rows.map(\.left).sorted()[rows.count / 5]
        let right = rows.map(\.right).sorted()[rows.count * 4 / 5]
        let stable = rows.filter { abs($0.left - left) <= 3 && abs($0.right - right) <= 3 }
        guard var top = stable.first?.y, var bottom = stable.last?.y,
            stable.count >= rows.count / 2, stable.count * 2 >= bottom - top,
            left >= 3, right + 3 < width, right - left + 1 >= 72, bottom - top + 1 >= 64,
            right - left <= 4 * (bottom - top), bottom - top <= 4 * (right - left),
            zip(rows, rows.dropFirst()).allSatisfy({ $1.y - $0.y <= 13 })
        else { return nil }
        // 一列贯通的底色可能是两张图之间的间隔，不能把整排图片作为一张。
        var gap = 0
        for x in (left + 4)...(right - 4) {
            let blank = stride(from: top, through: bottom, by: 8).allSatisfy { y in
                let start = (y + 3) * (width + 6) + 3
                return !distinct(start + 2, start + x)
            }
            gap = blank ? gap + 1 : 0
            if gap >= 4 { return nil }
        }
        // 浅色天空可能与一侧留白接近。沿另一侧可确认的边界延伸到首尾，避开吸顶导航。
        func hasEdge(_ y: Int) -> Bool {
            let start = (y + 3) * (width + 6) + 3
            return distinct(start + left - 3, start + left + 2) || distinct(start + right + 3, start + right - 2)
        }
        while top > 0 && hasEdge(top - 1) { top -= 1 }
        while bottom + 1 < height && hasEdge(bottom + 1) { bottom += 1 }
        return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }
}
