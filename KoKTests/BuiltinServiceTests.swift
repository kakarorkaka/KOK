//
//  BuiltinServiceTests.swift
//  KoKTests
//
//  内置服务的固定身份、模型形状和安装 UUID 持久化。
//

import XCTest

final class BuiltinServiceTests: XCTestCase {
    func testBuiltinProviderShape() {
        let installID = "00000000-0000-4000-8000-000000000001"
        let provider = KOKBuiltinService.makeProvider(installID: installID)

        XCTAssertEqual(provider.id, KOKBuiltinService.providerID)
        XCTAssertEqual(provider.name, KOKBuiltinService.providerName)
        XCTAssertEqual(provider.type, .openAICompatible)
        XCTAssertEqual(provider.apiURL, KOKBuiltinService.endpoint)
        XCTAssertEqual(provider.apiKey, installID)
        XCTAssertTrue(provider.isEnabled)
        XCTAssertTrue(provider.isBuiltIn)
        XCTAssertEqual(provider.note, "免配置")
        XCTAssertEqual(provider.models.count, 1)
        XCTAssertEqual(provider.models.first?.id, KOKBuiltinService.modelID)
        XCTAssertEqual(provider.models.first?.modelName, KOKBuiltinService.modelName)
        XCTAssertEqual(provider.models.first?.isEnabled, true)
    }

    func testInstallIDIsStableAndValid() {
        let suiteName = "BuiltinServiceTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = KOKBuiltinService.installID(defaults: defaults)
        let second = KOKBuiltinService.installID(defaults: defaults)

        XCTAssertNotNil(UUID(uuidString: first))
        XCTAssertEqual(first, second)
        XCTAssertEqual(defaults.string(forKey: KOKBuiltinService.installIDKey), first)
    }
}
