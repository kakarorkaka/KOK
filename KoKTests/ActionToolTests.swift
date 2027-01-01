import AppKit
import XCTest

@MainActor
final class ActionToolTests: XCTestCase {
    func testCatalogLeadsWithGuidedAIAndKeepsOriginalTools() async throws {
        let ideas = ActionIdea.catalog
        XCTAssertEqual(ideas.count, 9)
        XCTAssertEqual(ideas.prefix(3).map(\.name), ["帮我回复", "帮我想清楚", "提示词优化"])
        XCTAssertEqual(Set(ideas.map(\.name)).count, ideas.count)
        XCTAssertEqual(Set(ideas.map(\.id)).count, ideas.count)
        for category in ActionIdea.Category.allCases {
            XCTAssertEqual(ideas.filter { $0.category == category }.count, category == .featured ? 3 : 2)
        }
        XCTAssertEqual(ideas.filter { $0.matches("图片") }.count, 5)
        for keyword in ["链接", "网址", "文本"] {
            XCTAssertEqual(ideas.filter { $0.matches(keyword) }.count, 2)
        }
        XCTAssertEqual(ideas.filter { $0.matches("OCR") }.map(\.name), ["提取图中文字"])
        XCTAssertEqual(ideas.filter { $0.matches("二维码") }.count, 2)
        XCTAssertEqual(ideas.filter { $0.source == "AI" }.map(\.name), GuidedAction.featured.map(\.title) + ["提取重点"])
        for idea in ideas {
            guard case .action(let action) = idea.content else { return XCTFail("目录应只包含图片、链接和文本") }
            try ActionStore.validate(action)
            XCTAssertNotNil(NSImage(systemSymbolName: idea.icon, accessibilityDescription: nil))
        }
    }

    private func offline() -> ActionRun {
        ActionRun { _, _ in
            XCTFail("本机处理不应请求服务")
            return AsyncThrowingStream { $0.finish() }
        }
    }

    private func waitForResult(_ run: ActionRun) async throws {
        for _ in 0..<500 where run.busy { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(run.complete, "\(run.phase)")
    }

    func testQRClipboardRoundTripAndImageReset() async throws {
        let run = offline()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let url = "https://example.org/docs?id=7&tag=one#item"
        XCTAssertTrue(run.run(action: .local(.makeQR), text: url, config: nil))
        XCTAssertTrue(run.complete)
        XCTAssertNotNil(run.imageOutput)
        XCTAssertEqual(run.output, "")
        XCTAssertTrue(run.copyOutput(to: board))
        let data = try XCTUnwrap(ActionImage.clipboard(board))
        XCTAssertTrue(run.run(action: .local(.readQR), text: "忽略无关文字", config: nil, image: .clipboard(data)))
        XCTAssertNil(run.imageOutput)
        try await waitForResult(run)
        XCTAssertEqual(run.output, url)
        XCTAssertNotNil(run.imageInput)
        XCTAssertTrue(run.copyOutput(to: board))
        XCTAssertEqual(board.string(forType: .string), url)
        XCTAssertNil(ActionImage.clipboard(board))
        run.reset()
        XCTAssertNil(run.imageInput)
        XCTAssertFalse(run.copyOutput(to: board))
        XCTAssertEqual(board.string(forType: .string), url)
    }

    func testLocalOCRWithGeneratedExampleAndExplicitFile() async throws {
        let run = offline()
        let image = try ActionImage.sample(.readText)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(run.run(action: .local(.readText), text: "", config: nil, image: .file(file)))
        try await waitForResult(run)
        XCTAssertTrue(run.output.localizedCaseInsensitiveContains("design"), run.output)
        XCTAssertTrue(run.output.contains("10:30"), run.output)
    }

    func testInvalidInputsAndCancellationCannotPublishStaleResults() async throws {
        let run = offline()
        let action = KoKAction.local(.readQR)
        XCTAssertFalse(run.run(action: action, text: "不能使用文字代替图片", config: nil))
        XCTAssertFalse(run.run(action: .local(.makeQR), text: "file:///tmp/photo", config: nil))
        XCTAssertFalse(run.run(action: .local(.makeQR), text: "https://example.org/" + String(repeating: "x", count: 3000), config: nil))
        XCTAssertNil(run.imageOutput)
        XCTAssertTrue(run.run(action: action, text: "", config: nil, image: .clipboard(Data([0x00]))))
        for _ in 0..<150 where run.busy { try await Task.sleep(for: .milliseconds(10)) }
        guard case .failed = run.phase else { return XCTFail("损坏的图片应被拒绝") }
        XCTAssertTrue(run.run(action: action, text: "", config: nil, image: .sample(try ActionImage.sample(.readQR))))
        run.stop()
        XCTAssertFalse(run.complete)
        XCTAssertTrue(run.run(action: .local(.cleanLink), text: ActionTool.cleanLink.sampleURL, config: nil))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(run.imageInput)
        XCTAssertEqual(run.output, "https://example.com/guide?id=42#intro")
    }

    func testArchiveRoundTripAndNoImplicitConversion() async throws {
        let suite = "KoK-LocalTools-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ActionStore(defaults: defaults)
        let existing = ActionStore.summaryTemplate
        let local = KoKAction.local([.numbered], name: "旧编号")
        try store.save(existing)
        try store.save(local)
        for tool in ActionTool.allCases {
            let action = KoKAction.local(tool)
            try store.save(action)
            XCTAssertThrowsError(try ActionRun.request(action: action, text: "test"))
            var invalid = action
            invalid.instruction = "bad"
            XCTAssertThrowsError(try store.save(invalid))
            invalid = action
            invalid.localSteps = [.uppercase]
            XCTAssertThrowsError(try store.save(invalid))
            invalid = action
            invalid.allowsReplacement = true
            XCTAssertThrowsError(try store.save(invalid))
        }
        let reopened = ActionStore(defaults: defaults)
        XCTAssertEqual(reopened.actions, store.actions)
        for (id, version) in [(existing.id as UUID?, 1), (local.id, 2), (nil, 3)] {
            let data = try reopened.exportData(only: id)
            var file = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(file["version"] as? Int, version)
            let preview = try reopened.previewImport(data)
            XCTAssertTrue(preview.allSatisfy { !$0.isEnabled && $0.shortcut == nil })
            if version == 3 {
                XCTAssertEqual(preview.compactMap(\.tool), ActionTool.allCases)
                file["version"] = 2
                XCTAssertThrowsError(try reopened.previewImport(JSONSerialization.data(withJSONObject: file)))
            }
        }
        XCTAssertEqual(reopened.actions, store.actions)
    }

    func testWorkspaceDoesNotTreatImageAsTextOrReplaceSelection() async throws {
        let suite = "KoK-LocalTools-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ActionStore(defaults: defaults)
        let run = offline()
        let model = ActionWorkspace(store: store, run: run, engine: { XCTFail("不应读取提问服务"); return nil })
        let make = KoKAction.local(.makeQR)
        let read = KoKAction.local(.readQR)
        try store.save(make)
        try store.save(read)
        model.prepare(input: ActionInput(text: ActionTool.makeQR.sampleURL), action: nil, hint: nil)
        model.execute(make)
        let qr = try XCTUnwrap(run.imageOutput)
        model.continueWithResult()
        XCTAssertEqual(model.chosen, make)
        model.back()
        model.execute(read, image: .sample(qr))
        try await waitForResult(run)
        XCTAssertNil(model.input.replacement(for: read, complete: true))
        model.continueWithResult()
        XCTAssertEqual(model.input.text, ActionTool.makeQR.sampleURL)
        XCTAssertNil(model.input.origin)
        XCTAssertNil(run.imageInput)
        try store.remove(id: read.id)
        model.execute(read, image: .sample(qr))
        XCTAssertNil(model.chosen)
        XCTAssertFalse(run.busy)
    }
}
