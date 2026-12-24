//
//  ScreenshotPageTranslationTests.swift
//  KoKTests
//
//  截图整页翻译：OCR 文本分段与翻译流程状态。
//

import XCTest
import AppKit
import CoreGraphics

@MainActor
final class ScreenshotPageTranslationTests: XCTestCase {
    func testShortTextStaysOneChunk() {
        XCTAssertEqual(
            ScreenshotTextChunker.chunks(from: "第一行\n第二行", maxCharacters: 100),
            ["第一行\n第二行"]
        )
    }

    func testLongTextSplitsAtLinesAndKeepsAllText() {
        let lines = (1...20).map { "第 \($0) 行：这是一段用于检验长文本分段的文字。" }
        let text = lines.joined(separator: "\n")
        let chunks = ScreenshotTextChunker.chunks(from: text, maxCharacters: 80)

        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 80 })
        XCTAssertEqual(chunks.joined(separator: "\n"), text)
    }

    func testBlankTextHasNoChunks() {
        XCTAssertTrue(ScreenshotTextChunker.chunks(from: "  \n\n  ").isEmpty)
    }

    func testSingleLongLineIsHardSplit() {
        let text = String(repeating: "a", count: 250)
        let chunks = ScreenshotTextChunker.chunks(from: text, maxCharacters: 100)

        XCTAssertEqual(chunks.count, 3)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 100 })
        XCTAssertEqual(chunks.joined(), text)
    }

    func testModelRecognizesTranslatesAndKeepsEngineAndTarget() async throws {
        let image = ScreenshotRenderedImage(
            pngData: try makePNG(),
            tiffData: nil,
            pixelWidth: 10,
            pixelHeight: 10
        )
        let target = TranslationTarget(
            code: "EN-US",
            languageName: "English",
            sourceName: "Simplified Chinese"
        )
        let engine = EngineConfig(
            id: UUID(),
            name: "测试翻译引擎",
            type: .openAICompatible,
            apiURL: "https://example.invalid/v1/chat/completions",
            apiKey: "test",
            modelName: "test-model",
            isEnabled: true
        )
        var calls: [(String, TranslationTarget, EngineConfig)] = []

        let model = ScreenshotPageTranslationModel(
            targetProvider: { _ in target },
            engineProvider: { engine },
            recognizer: { _ in "第一行\n第二行" },
            translator: { text, target, engine in
                calls.append((text, target, engine))
                return "T:" + text
            }
        )

        model.start(output: image)
        try await waitUntil(timeout: 3) { model.phase == .done }

        XCTAssertEqual(model.sourceText, "第一行\n第二行")
        XCTAssertEqual(model.engineName, "测试翻译引擎")
        XCTAssertEqual(model.targetLanguage, "English")
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.0, "第一行\n第二行")
        XCTAssertEqual(calls.first?.1.languageName, "English")
        XCTAssertEqual(calls.first?.2.name, "测试翻译引擎")
        XCTAssertEqual(model.translatedText, "T:第一行\n第二行")
    }

    func testModelReportsMissingEngineWithoutStartingOCR() async throws {
        let image = ScreenshotRenderedImage(
            pngData: try makePNG(),
            tiffData: nil,
            pixelWidth: 10,
            pixelHeight: 10
        )
        var recognitionCalls = 0
        let model = ScreenshotPageTranslationModel(
            targetProvider: { _ in
                TranslationTarget(code: "EN-US", languageName: "English", sourceName: "Auto")
            },
            engineProvider: { nil },
            recognizer: { _ in
                recognitionCalls += 1
                return "text"
            },
            translator: { text, _, _ in text }
        )

        model.start(output: image)

        if case .failed(let message) = model.phase {
            XCTAssertTrue(message.contains("翻译服务"))
        } else {
            XCTFail("expected failed phase, got \(model.phase)")
        }
        XCTAssertEqual(recognitionCalls, 0)
    }

    func testModelTranslatesEveryChunkInOrder() async throws {
        let image = ScreenshotRenderedImage(
            pngData: try makePNG(),
            tiffData: nil,
            pixelWidth: 10,
            pixelHeight: 10
        )
        let longText = (1...80)
            .map { "Line \($0): the quick brown fox jumps over the lazy dog." }
            .joined(separator: "\n")
        let expectedChunks = ScreenshotTextChunker.chunks(from: longText)
        XCTAssertGreaterThan(expectedChunks.count, 1)

        var received: [String] = []
        let model = ScreenshotPageTranslationModel(
            targetProvider: { _ in
                TranslationTarget(code: "ZH", languageName: "Chinese", sourceName: "English")
            },
            engineProvider: {
                EngineConfig(
                    id: UUID(),
                    name: "分块翻译引擎",
                    type: .openAICompatible,
                    apiURL: "https://example.invalid/v1/chat/completions",
                    apiKey: "test",
                    modelName: "test-model",
                    isEnabled: true
                )
            },
            recognizer: { _ in longText },
            translator: { text, _, _ in
                received.append(text)
                return "译[\(received.count)]"
            }
        )

        model.start(output: image)
        try await waitUntil(timeout: 3) { model.phase == .done }

        XCTAssertEqual(received, expectedChunks)
        XCTAssertEqual(
            model.translatedText,
            expectedChunks.indices.map { "译[\($0 + 1)]" }.joined(separator: "\n")
        )
    }

    // MARK: - 辅助

    private func waitUntil(
        timeout: TimeInterval,
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("等待状态超时")
    }

    private func makePNG() throws -> Data {
        let image = NSImage(size: NSSize(width: 10, height: 10))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 10, height: 10).fill()
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}
