import XCTest

@MainActor
final class VoicePolishRouteTests: XCTestCase {
    private var builtIn: EngineConfig {
        EngineConfig(id: KOKBuiltinService.modelID, name: "Test", type: .openAICompatible,
                     apiURL: KOKBuiltinService.productionEndpoint, apiKey: "fixture",
                     modelName: KOKBuiltinService.modelName, isEnabled: true)
    }

    func testOnlyOptedInProductionModelIsEligible() {
        XCTAssertFalse(VoicePolishRoute.isDirect(config: builtIn, enabled: false))
        XCTAssertTrue(VoicePolishRoute.isDirect(config: builtIn, enabled: true))
        var config = builtIn
        config.id = UUID()
        XCTAssertFalse(VoicePolishRoute.isDirect(config: config, enabled: true))
        config = builtIn
        config.type = .gemini
        XCTAssertFalse(VoicePolishRoute.isDirect(config: config, enabled: true))
        config = builtIn
        config.modelName = "another-model"
        XCTAssertFalse(VoicePolishRoute.isDirect(config: config, enabled: true))
        for url in ["http://api.openvoice.top/v1/chat/completions",
                    "https://api.openvoice.top.example.invalid/v1/chat/completions",
                    "https://example.invalid/api.openvoice.top/v1/chat/completions",
                    KOKBuiltinService.productionEndpoint + "?test",
                    KOKBuiltinService.productionEndpoint + "/other"] {
            config = builtIn
            config.apiURL = url
            XCTAssertFalse(VoicePolishRoute.isDirect(config: config, enabled: true))
        }
    }

    func testDirectSessionHasNoProxyOrRedirects() async throws {
        let session = VoicePolishRoute.makeSession()
        defer { session.invalidateAndCancel() }
        XCTAssertEqual(session.configuration.connectionProxyDictionary?.count, 0)
        XCTAssertFalse(session.configuration.httpShouldSetCookies)
        XCTAssertNil(session.configuration.urlCache)
        let delegate = try XCTUnwrap(session.delegate as? VoicePolishRoute.NoRedirects)
        let url = try XCTUnwrap(URL(string: "https://example.invalid/"))
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil))
        let task = session.dataTask(with: url)
        defer { task.cancel() }
        let redirect: URLRequest? = await withCheckedContinuation { c in
            delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: url)) {
                c.resume(returning: $0)
            }
        }
        XCTAssertNil(redirect)
    }

    func testVoiceRejectsTruncationAndRefusalEvenWithSomeText() throws {
        let client = LLMClient()
        for json in [
            #"{"choices":[{"message":{"content":"周五发"},"finish_reason":"length"}]}"#,
            #"{"choices":[{"message":{"content":"周五发"},"finish_reason":"content_filter"}]}"#,
            #"{"choices":[{"message":{"content":"周五发","refusal":"refused"},"finish_reason":"stop"}]}"#
        ] {
            let data = Data(json.utf8)
            XCTAssertThrowsError(try client.parseOpenAI(data, engine: "test", forVoicePolish: true))
            XCTAssertEqual(try client.parseOpenAI(data, engine: "test").text, "周五发")
        }
        let plain = Data(#"{"choices":[{"message":{"content":"周五发。"}}],"usage":{"prompt_tokens":10,"completion_tokens":3}}"#.utf8)
        XCTAssertEqual(try client.parseOpenAI(plain, engine: "test", forVoicePolish: true).usage?.totalTokens, 13)
    }

    func testVoiceUsesCompleteGeminiAnswerAndExcludesThoughts() throws {
        let client = LLMClient()
        let json = #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"内部推理"},{"text":"周五发，"},{"text":"今天先别发。"}]},"finishReason":"STOP"}]}"#
        let text = try client.parseGemini(Data(json.utf8), engine: "test", forVoicePolish: true).text
        XCTAssertEqual(text, "周五发，今天先别发。")
        for reason in ["MAX_TOKENS", "SAFETY"] {
            let truncated = Data(json.replacingOccurrences(of: "STOP", with: reason).utf8)
            XCTAssertThrowsError(try client.parseGemini(truncated, engine: "test", forVoicePolish: true))
        }
    }
}
