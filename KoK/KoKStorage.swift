import Foundation

/// UserDefaults 和钥匙串随应用标识隔离，显式拼接的文件目录也必须隔离。
nonisolated enum KoKStorage {
    static let creatorPreviewID = "Translator-App.KoK.CreatorPreview"

    static func folder(for identifier: String?) -> String {
        identifier == creatorPreviewID ? "KoK-CreatorPreview" : "KoK"
    }

    static var folder: String { folder(for: Bundle.main.bundleIdentifier) }
}
