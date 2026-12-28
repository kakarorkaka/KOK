//
//  StreamContractTests.swift
//  KoKTests
//
//  阶段 4：同一组 SSE 样本 tests/contracts/streaming/*.json 由
//  windows/tests/KoK.Windows.Core.Tests/StreamContractTests.cs 一起消费。
//  Mac 流式循环在 data 负载包含 "error" 时调用 LLMClient.checkResponseBody；
//  逐帧重放生产解析器，核对增量正文及错误。
//

import Foundation
import XCTest

@MainActor
final class StreamContractTests: XCTestCase {
    private struct Sample: Decodable {
        /// chunks：流在完成或报错前应逐块产出的文本。
        /// streamError：必须由顶层 SSE error 报错而不能当正常完成。
        /// errorCode：非空时，必须出现在错误详情里。
        /// needsSettings：非空时，断言可操作的设置类错误标记。
        /// blankBody：原始响应体只有空白，响应体检查必须报 emptyResponse。
        struct Expected: Decodable {
            let chunks: [String]
            let streamError: Bool
            let errorCode: String?
            let needsSettings: Bool?
            let blankBody: Bool
        }

        let id: String
        let protocolName: String
        let body: String
        let expected: Expected

        enum CodingKeys: String, CodingKey {
            case id
            case protocolName = "protocol"
            case body
            case expected
        }
    }

    private func loadSamples() throws -> [Sample] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let directory = root.appendingPathComponent("tests/contracts/streaming", isDirectory: true)
        let urls = try FileManager.default
            .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertFalse(urls.isEmpty, "No shared contract samples found in \(directory.path)")
        return try urls.map { url in
            let data = try Data(contentsOf: url)
            do {
                return try JSONDecoder().decode(Sample.self, from: data)
            } catch {
                XCTFail("\(url.lastPathComponent): \(error)")
                throw error
            }
        }
    }

    func testSharedSamplesCoverRequiredStreamCases() throws {
        let samples = try loadSamples()
        XCTAssertGreaterThanOrEqual(samples.count, 10)
        XCTAssertEqual(Set(samples.map(\.id)).count, samples.count, "Duplicate sample ids")

        let ids = Set(samples.map(\.id))
        for required in [
            "openai-stream-normal",
            "openai-stream-partial-then-error",
            "openai-stream-error-before-content",
            "openai-stream-error-null",
            "openai-stream-nested-error",
            "openai-stream-empty-body",
            "openai-stream-whitespace-body",
            "gemini-stream-partial-then-error",
        ] {
            XCTAssertTrue(ids.contains(required), "Missing shared sample \(required)")
        }
    }

    func testSharedSamplesUseRealResponseChecker() throws {
        for sample in try loadSamples() {
            try assertStreamOutcome(sample)
        }
    }

    /// 与 LLMClient.performStream 的循环一致：只看 `data:` 行，负载为空跳过，
    /// `[DONE]` 结束；负载含 `"error"` 时调用真实的 LLMClient.checkResponseBody。
    private func assertStreamOutcome(_ sample: Sample,
                                     file: StaticString = #filePath,
                                     line: UInt = #line) throws {
        var deliveredError: Error?
        var sawErrorPayload = false
        var chunks: [String] = []
        let type: EngineConfig.EngineType = sample.protocolName == "gemini" ? .gemini : .openAICompatible

        for rawLine in sample.body.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }) {
            let lineText = String(rawLine)
            guard lineText.hasPrefix("data:") else { continue }
            let payload = String(lineText.dropFirst("data:".count))
                .trimmingCharacters(in: .whitespaces)
            if payload.isEmpty { continue }
            if payload == "[DONE]" { break }

            do {
                if let text = try LLMClient.streamText(payload, type: type, engine: "Contract") {
                    chunks.append(text)
                }
            } catch {
                deliveredError = error
                sawErrorPayload = true
                break
            }
        }

        XCTAssertEqual(chunks, sample.expected.chunks, sample.id, file: file, line: line)
        if sample.expected.streamError {
            XCTAssertTrue(sawErrorPayload,
                          "\(sample.id): expected an SSE top-level error",
                          file: file, line: line)
            let serviceError = try XCTUnwrap(
                deliveredError as? ServiceError,
                "\(sample.id): SSE error was not a ServiceError",
                file: file, line: line
            )
            guard case .apiError(_, let detail) = serviceError else {
                XCTFail("\(sample.id): expected apiError, got \(serviceError)", file: file, line: line)
                return
            }
            if let code = sample.expected.errorCode {
                XCTAssertTrue(detail.contains(code),
                              "\(sample.id): error detail is missing \(code)",
                              file: file, line: line)
            }
            XCTAssertFalse(
                LLMClient.streamUnsupported(serviceError),
                "\(sample.id): an in-band SSE error must not be replayed as a non-streaming request",
                file: file, line: line
            )
            if let needsSettings = sample.expected.needsSettings {
                XCTAssertEqual(serviceError.needsEngineSettings, needsSettings,
                               "\(sample.id): unexpected settings flag",
                               file: file, line: line)
            }
        } else {
            XCTAssertFalse(
                sawErrorPayload,
                "\(sample.id): unexpected SSE error \(String(describing: deliveredError))",
                file: file, line: line
            )
        }

        if sample.expected.blankBody {
            XCTAssertThrowsError(
                try LLMClient.checkResponseBody(Data(sample.body.utf8), engine: "Contract"),
                "\(sample.id): blank body must be an empty response",
                file: file, line: line
            ) { error in
                guard case .emptyResponse = error as? ServiceError else {
                    XCTFail("\(sample.id): expected emptyResponse, got \(error)", file: file, line: line)
                    return
                }
            }
        }
    }
}
