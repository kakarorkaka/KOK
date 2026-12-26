//
//  CredentialStoreTests.swift
//  KoKTests
//
//  凭据安全存储：读时迁移明文、写失败不丢数据、删除要两边都清。
//

import XCTest

@MainActor
final class CredentialStoreTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "kok.credential.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    // MARK: - SecureCredentials

    func testReadMigratesLegacyPlaintextAndClearsIt() {
        let store = InMemoryCredentialStore()
        let credentials = SecureCredentials(store: store, defaults: defaults)
        defaults.set("sk-legacy", forKey: "legacy_key")

        let value = credentials.value(for: "account.a", legacyKey: "legacy_key")

        XCTAssertEqual(value, "sk-legacy")
        XCTAssertEqual(store.value(for: "account.a"), "sk-legacy")
        XCTAssertNil(defaults.string(forKey: "legacy_key"), "迁移成功后明文必须清掉")
    }

    func testReadKeepsPlaintextWhenSecureStoreRejectsWrites() {
        let store = InMemoryCredentialStore(allowsWrites: false)
        let credentials = SecureCredentials(store: store, defaults: defaults)
        defaults.set("sk-legacy", forKey: "legacy_key")

        let value = credentials.value(for: "account.a", legacyKey: "legacy_key")

        XCTAssertEqual(value, "sk-legacy", "读不到安全存储时必须退回明文，功能不能因此失效")
        XCTAssertEqual(defaults.string(forKey: "legacy_key"), "sk-legacy", "写不进去时明文必须保留")
    }

    func testSetValueWinsOverLegacyAndClearsIt() {
        let store = InMemoryCredentialStore()
        let credentials = SecureCredentials(store: store, defaults: defaults)
        defaults.set("sk-legacy", forKey: "legacy_key")

        credentials.setValue("sk-new", for: "account.a", legacyKey: "legacy_key")

        XCTAssertEqual(store.value(for: "account.a"), "sk-new")
        XCTAssertNil(defaults.string(forKey: "legacy_key"))
        XCTAssertEqual(credentials.value(for: "account.a", legacyKey: "legacy_key"), "sk-new")
    }

    func testSetEmptyValueRemovesBothSides() {
        let store = InMemoryCredentialStore(storage: ["account.a": "sk-old"])
        let credentials = SecureCredentials(store: store, defaults: defaults)
        defaults.set("sk-legacy", forKey: "legacy_key")

        credentials.setValue("   ", for: "account.a", legacyKey: "legacy_key")

        XCTAssertNil(store.value(for: "account.a"))
        XCTAssertNil(defaults.string(forKey: "legacy_key"))
    }

    func testSetValueFallsBackToPlaintextWhenStoreRejectsWrites() {
        let store = InMemoryCredentialStore(allowsWrites: false)
        let credentials = SecureCredentials(store: store, defaults: defaults)

        credentials.setValue("sk-new", for: "account.a", legacyKey: "legacy_key")

        XCTAssertNil(store.value(for: "account.a"))
        XCTAssertEqual(defaults.string(forKey: "legacy_key"), "sk-new", "写不进去时必须退回明文，不能丢用户刚填的 Key")
    }

    func testRemoveValueClearsBothSides() {
        let store = InMemoryCredentialStore(storage: ["account.a": "sk-old"])
        let credentials = SecureCredentials(store: store, defaults: defaults)
        defaults.set("sk-legacy", forKey: "legacy_key")

        credentials.removeValue(for: "account.a", legacyKey: "legacy_key")

        XCTAssertNil(store.value(for: "account.a"))
        XCTAssertNil(defaults.string(forKey: "legacy_key"))
    }

    // MARK: - EngineManager 服务商凭据

    private func makeProvider(name: String, apiKey: String) -> Provider {
        Provider(
            id: UUID(),
            name: name,
            type: .openAICompatible,
            apiURL: "https://example.com/v1/chat/completions",
            apiKey: apiKey,
            isEnabled: true,
            models: [ProviderModel(id: UUID(), name: "m", modelName: "m", isEnabled: true)]
        )
    }

    private func storedProviders() -> [Provider]? {
        guard let data = defaults.data(forKey: "provider_store_v2") else { return nil }
        return try? JSONDecoder().decode([Provider].self, from: data)
    }

    func testEngineManagerMovesProviderKeyOutOfDefaults() throws {
        let provider = makeProvider(name: "Mine", apiKey: "sk-plain")
        defaults.set(try JSONEncoder().encode([provider]), forKey: "provider_store_v2")

        let store = InMemoryCredentialStore()
        let manager = EngineManager(
            credentials: SecureCredentials(store: store, defaults: defaults),
            defaults: defaults
        )

        XCTAssertEqual(manager.providers.first(where: { $0.id == provider.id })?.apiKey, "sk-plain",
                       "内存里必须仍然拿得到 Key，翻译链路不受影响")
        XCTAssertEqual(store.value(for: CredentialAccount.provider(provider.id)), "sk-plain")

        let persisted = try XCTUnwrap(storedProviders())
        XCTAssertEqual(persisted.first(where: { $0.id == provider.id })?.apiKey, "",
                       "落盘的 JSON 不能再带明文 Key")
        XCTAssertEqual(manager.securedCredentialCount, 1)
    }

    func testEngineManagerKeepsPlaintextWhenSecureStoreIsUnavailable() throws {
        let provider = makeProvider(name: "Mine", apiKey: "sk-plain")
        defaults.set(try JSONEncoder().encode([provider]), forKey: "provider_store_v2")

        let store = InMemoryCredentialStore(allowsWrites: false)
        let manager = EngineManager(
            credentials: SecureCredentials(store: store, defaults: defaults),
            defaults: defaults
        )

        XCTAssertEqual(manager.providers.first(where: { $0.id == provider.id })?.apiKey, "sk-plain")
        let persisted = try XCTUnwrap(storedProviders())
        XCTAssertEqual(persisted.first(where: { $0.id == provider.id })?.apiKey, "sk-plain",
                       "钥匙串不可用时必须保留明文，不能把用户凭据弄丢")
    }

    func testEngineManagerPrefersSecureStoreOverStalePlaintext() throws {
        let provider = makeProvider(name: "Mine", apiKey: "sk-stale")
        defaults.set(try JSONEncoder().encode([provider]), forKey: "provider_store_v2")

        let store = InMemoryCredentialStore(storage: [CredentialAccount.provider(provider.id): "sk-fresh"])
        let manager = EngineManager(
            credentials: SecureCredentials(store: store, defaults: defaults),
            defaults: defaults
        )

        XCTAssertEqual(manager.providers.first(where: { $0.id == provider.id })?.apiKey, "sk-fresh",
                       "安全存储里的值优先于 JSON 里的旧明文")
        let persisted = try XCTUnwrap(storedProviders())
        XCTAssertEqual(persisted.first(where: { $0.id == provider.id })?.apiKey, "")
    }

    func testDeletingProviderRemovesItsCredential() throws {
        let provider = makeProvider(name: "Mine", apiKey: "sk-plain")
        defaults.set(try JSONEncoder().encode([provider]), forKey: "provider_store_v2")

        let store = InMemoryCredentialStore()
        let manager = EngineManager(
            credentials: SecureCredentials(store: store, defaults: defaults),
            defaults: defaults
        )
        XCTAssertNotNil(store.value(for: CredentialAccount.provider(provider.id)))

        manager.deleteProvider(id: provider.id)

        XCTAssertNil(store.value(for: CredentialAccount.provider(provider.id)),
                     "删除服务商时钥匙串里的 Key 也要一起删掉")
    }

    func testUpdatingProviderKeyRewritesSecureStore() throws {
        let provider = makeProvider(name: "Mine", apiKey: "sk-old")
        defaults.set(try JSONEncoder().encode([provider]), forKey: "provider_store_v2")

        let store = InMemoryCredentialStore()
        let manager = EngineManager(
            credentials: SecureCredentials(store: store, defaults: defaults),
            defaults: defaults
        )

        var updated = provider
        updated.apiKey = "sk-new"
        manager.updateProvider(updated)

        XCTAssertEqual(store.value(for: CredentialAccount.provider(provider.id)), "sk-new")
        let persisted = try XCTUnwrap(storedProviders())
        XCTAssertEqual(persisted.first(where: { $0.id == provider.id })?.apiKey, "")
    }
}
