import AppKit

/// Read-only support for locally saved images from earlier releases.
struct GeneratedImage: Equatable {
    let fileURL: URL
    let width: Int
    let height: Int
    let byteCount: Int

    /// 从「结果历史」里恢复一张图（重启后接着看对话时需要）
    static func fromStoredFile(named name: String, in directory: URL) -> GeneratedImage? {
        let url = directory.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        var width = 0, height = 0
        if let rep = NSBitmapImageRep(data: data) {
            width = rep.pixelsWide
            height = rep.pixelsHigh
        }
        return GeneratedImage(fileURL: url, width: width, height: height, byteCount: data.count)
    }

    var dimensionText: String { "\(width)×\(height)" }

    var sizeText: String {
        if byteCount < 1024 * 1024 {
            return "\(max(1, byteCount / 1024)) KB"
        }
        return String(format: "%.1f MB", Double(byteCount) / 1024 / 1024)
    }
}
