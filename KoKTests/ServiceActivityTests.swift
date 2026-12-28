import XCTest

@MainActor
final class ServiceActivityTests: XCTestCase {
    private func config() -> EngineConfig {
        EngineConfig(id: UUID(), name: "private-name", type: .openAICompatible,
                     apiURL: "https://private-host.invalid", apiKey: "private-key",
                     modelName: "private-model", isEnabled: true)
    }

    func testOnlySafeSummaryAndTimesSurviveReload() async throws {
        let suite = "kok.service-activity.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = config()
        let activity = ServiceActivity(defaults: defaults) { _ in engine }
        let start = Date(timeIntervalSince1970: 100)
        activity.recordSuccess(using: engine, at: start)
        let error = ServiceError.apiError(engine.name, "401 private-content private-key")
        activity.recordFailure(using: engine, error: error, at: start.addingTimeInterval(1))
        let loaded = ServiceActivity(defaults: defaults) { _ in engine }
        let record = try XCTUnwrap(loaded.records[engine.id])
        XCTAssertTrue(record.needsAttention)
        XCTAssertEqual(record.lastSuccess, start)
        XCTAssertEqual(record.failureSummary, ServiceError.safeSummary(for: error))
        let data = try XCTUnwrap(defaults.data(forKey: "service_activity_v1"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private-"))
        loaded.recordSuccess(using: engine, at: start.addingTimeInterval(2))
        XCTAssertEqual(loaded.records[engine.id]?.needsAttention, false)
        XCTAssertEqual(loaded.records[engine.id]?.lastFailure, start.addingTimeInterval(1))
    }

    func testCancelledAndTemporaryRequestsDoNotReplaceHealthStatus() async throws {
        let suite = "kok.service-activity.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = config()
        let activity = ServiceActivity(defaults: defaults) { id in id == engine.id ? engine : nil }
        activity.recordSuccess(using: config())
        activity.recordFailure(using: engine, error: CancellationError())
        activity.recordFailure(using: engine, error: URLError(.cancelled))
        XCTAssertTrue(activity.records.isEmpty)
    }

    func testEditedAndDeletedProvidersInvalidateOldChecks() async throws {
        let suite = "kok.service-activity.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentials = SecureCredentials(store: InMemoryCredentialStore(), defaults: defaults)
        let manager = EngineManager(credentials: credentials, defaults: defaults)
        let model = ProviderModel(id: UUID(), name: "model", modelName: "m", isEnabled: true)
        var provider = Provider(id: UUID(), name: "Demo", type: .openAICompatible,
                                apiURL: "https://example.invalid", apiKey: "test", isEnabled: true, models: [model])
        manager.addProvider(provider)
        let old = try XCTUnwrap(manager.engines.first { $0.id == model.id })
        manager.activity.recordSuccess(using: old)
        XCTAssertNotNil(manager.activity.records[model.id])
        provider.apiKey = "changed"
        manager.updateProvider(provider)
        manager.activity.recordFailure(using: old, error: URLError(.timedOut))
        XCTAssertNil(manager.activity.records[model.id])
        let edited = try XCTUnwrap(manager.engines.first { $0.id == model.id })
        manager.activity.recordSuccess(using: edited)
        XCTAssertNotNil(manager.activity.records[model.id])
        manager.deleteProvider(id: provider.id)
        XCTAssertNil(manager.activity.records[model.id])
    }
}
