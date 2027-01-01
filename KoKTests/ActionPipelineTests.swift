#if DEBUG
import AppKit
import XCTest

/// 在 URLSession 边界截获合成请求。不会连接真实账户、使用麦克风或修改系统剪贴板。
private nonisolated final class ActionFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.host == "fixture.invalid", request.httpMethod == "POST" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = stream.read(&bytes, maxLength: bytes.count)
                guard n > 0 else { break }
                data.append(contentsOf: bytes.prefix(n))
            }
        }
        guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let messages = body["messages"] as? [[String: Any]], messages.count == 2,
              messages.first?["role"] as? String == "system", messages.last?["role"] as? String == "user" else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotParseResponse)); return
        }
        if url.path == "/reference" {
            guard let parts = messages.last?["content"] as? [[String: Any]], parts.count == 2,
                  parts[0]["text"] as? String == "合成的客户消息",
                  parts[1]["type"] as? String == "image_url",
                  let image = parts[1]["image_url"] as? [String: String],
                  image["url"]?.hasPrefix("data:image/jpeg;base64,") == true else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotParseResponse)); return
            }
        } else if let text = messages.last?["content"] as? String, ["合成的客户消息", "收到，谢谢！"].contains(text) {
            // 文本分支沿用纯字符串协议。
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotParseResponse)); return
        }
        let part = #"data: {"choices":[{"index":0,"delta":{"content":"收到，谢谢！"}}]}"#
        let end = url.path != "/truncated" ? "data: [DONE]\n\n" : ""
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type":"text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((part + "\n\n" + end).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class ActionPipelineTests: XCTestCase {
    func testRealRequestAndStreamParsingThroughWorkspace() async throws {
        let domain = "KoKFixture-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = ActionStore(defaults: defaults)
        try store.save(XCTUnwrap(ActionStore.templates.first { $0.name == "帮我回复" }))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ActionFixtureProtocol.self]
        let transport = URLSession(configuration: configuration)
        defer { transport.invalidateAndCancel() }
        let client = LLMClient()
        client.testTransport = transport
        var config = EngineConfig(id: UUID(), name: "测试服务", type: .openAICompatible,
                                  apiURL: "https://fixture.invalid/complete", apiKey: "fixture", modelName: "test", isEnabled: true)
        let run = ActionRun(timeout: .seconds(3)) { client.actionStream(messages: $0, using: $1) }
        let model = ActionWorkspace(store: store, run: run, engine: { config })
        model.prepare(input: .init(text: "合成的客户消息"), action: nil, hint: nil)
        model.query = "回复"
        model.chooseHighlighted()
        for _ in 0..<100 where run.busy { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(run.phase, .complete)
        XCTAssertEqual(run.output, "收到，谢谢！")
        model.continueWithResult()
        XCTAssertNil(model.input.origin)
        XCTAssertNil(model.chosen)
        XCTAssertEqual(model.input.text, "收到，谢谢！")
        config.apiURL = "https://fixture.invalid/reference"
        let sample = NSBitmapImageRep(cgImage: try ActionImage.sample(.readText))
        let data = try XCTUnwrap(sample.representation(using: .png, properties: [:]))
        var input = ActionInput(text: "合成的客户消息")
        input.reference = try ActionReference(data: data)
        model.prepare(input: input, action: nil, hint: nil)
        model.chooseHighlighted()
        XCTAssertEqual(run.phase, .idle, "选中参考图后必须等用户确认")
        model.execute(try XCTUnwrap(model.chosen))
        for _ in 0..<100 where run.busy { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(run.phase, .complete)
        XCTAssertEqual(run.output, "收到，谢谢！")
        model.continueWithResult()
        XCTAssertNil(model.input.reference)
        config.apiURL = "https://fixture.invalid/truncated"
        model.query = "把语气变得更正式"
        model.chooseHighlighted()
        for _ in 0..<100 where run.busy { try await Task.sleep(for: .milliseconds(20)) }
        guard case .failed = run.phase else { return XCTFail("缺少完成标志，不能算作成功") }
        XCTAssertFalse(run.complete)
        XCTAssertTrue(model.isTemporary)
        model.continueWithResult()
        XCTAssertNotNil(model.chosen)
        XCTAssertEqual(store.actions.map(\.name), ["帮我回复"])
    }
}
#endif
