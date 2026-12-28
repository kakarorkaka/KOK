//
//  BuiltinRelayIntegrationTests.swift
//  KoKTests
//
//  可选的线上联调测试。默认跳过；需要连真实生产 endpoint 时显式打开。
//  运行：KOK_RUN_LIVE_RELAY_TESTS=1 xcodebuild test ...，或创建 /tmp/kok-run-live-relay-tests。
//

import XCTest

final class BuiltinRelayIntegrationTests: XCTestCase {
    private func requireLiveRelay() throws {
        let environmentEnabled = ProcessInfo.processInfo.environment["KOK_RUN_LIVE_RELAY_TESTS"] == "1"
        let markerEnabled = FileManager.default.fileExists(atPath: "/tmp/kok-run-live-relay-tests")
        guard environmentEnabled || markerEnabled else {
            throw XCTSkip("Set KOK_RUN_LIVE_RELAY_TESTS=1 or create /tmp/kok-run-live-relay-tests to call the production relay")
        }
    }

    func testLiveStream() async throws {
        try requireLiveRelay()

        let installID = UUID().uuidString
        let provider = KOKBuiltinService.makeProvider(installID: installID)
        let model = try XCTUnwrap(provider.models.first)
        let config = EngineConfig(
            id: model.id,
            name: model.name,
            type: provider.type,
            apiURL: provider.apiURL,
            apiKey: installID,
            modelName: model.modelName,
            isEnabled: true
        )

        var output = ""
        for try await chunk in LLMClient().stream(
            messages: [ChatMessage(role: .user, content: "Translate into Chinese, translation only: See you next Friday.")],
            using: config
        ) {
            output += chunk
        }
        XCTAssertTrue(output.contains("五"), "Expected a Chinese translation of Friday")
    }

    func testLiveUsage() async throws {
        try requireLiveRelay()

        let usage = try await BuiltinServiceClient.fetchUsage()
        XCTAssertEqual(usage.model, KOKBuiltinService.modelName)
        XCTAssertGreaterThan(usage.install.limit, 0)
    }
}
