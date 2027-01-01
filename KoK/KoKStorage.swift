import Foundation

/// UserDefaults 和钥匙串随应用标识隔离，显式拼接的文件目录也必须隔离。
nonisolated enum KoKStorage {
    static let creatorPreviewID = "Translator-App.KoK.CreatorPreview"

    static func folder(for identifier: String?) -> String {
        identifier == creatorPreviewID ? "KoK-CreatorPreview" : "KoK"
    }

    static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || NSClassFromString("XCTestCase") != nil
    static var folder: String { folder(for: Bundle.main.bundleIdentifier) }

    private static let fixtureDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("KoK-Tests-\(UUID().uuidString)", isDirectory: true)

    static func directory(in base: URL) -> URL {
        isTesting ? fixtureDirectory : base.appendingPathComponent(folder, isDirectory: true)
    }
}
