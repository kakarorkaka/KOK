import AppKit
import XCTest

@MainActor
final class ActionReferenceTests: XCTestCase {
    func testUniversalPanelSeparatesQuestionMaterialsAndActions() async throws {
        let domain = "KoK.Universal.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = ActionStore(defaults: defaults)
        let config = EngineConfig(id: UUID(), name: "模拟", type: .openAICompatible, apiURL: "", apiKey: "", modelName: "test", isEnabled: true)
        var sent: [[ChatMessage]] = []
        let run = ActionRun { messages, _ in
            sent.append(messages)
            return AsyncThrowingStream { $0.yield("已回答"); $0.finish() }
        }
        let panel = ActionWorkspace(store: store, run: run, suggestions: GuidedAction.featured.map(\.template), engine: { config })
        let ref = try ActionReference(data: picture())
        panel.prepare(input: ActionInput(reference: ref), action: nil, hint: nil)
        XCTAssertNil(panel.chosen)
        XCTAssertEqual(panel.choices.map(\.name), ["帮我回复", "帮我想清楚", "提示词优化"])
        panel.setText("本次选中的私有内容")
        panel.ask()
        XCTAssertFalse(panel.asking)
        panel.applySpokenIntent("只比较两个方案", warning: nil)
        XCTAssertTrue(sent.isEmpty)
        panel.ask()
        panel.ask()
        for _ in 0..<100 where run.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(run.complete)
        XCTAssertFalse(panel.stageShortcut(id: nil))
        panel.ask()
        XCTAssertTrue(run.complete)
        XCTAssertEqual(sent.count, 1)
        let user = try XCTUnwrap(sent.first?.last)
        XCTAssertEqual(user.role, .user)
        XCTAssertTrue(user.content.contains("只比较两个方案"))
        XCTAssertTrue(user.content.contains("本次选中的私有内容"))
        XCTAssertTrue(user.hasImage)
        XCTAssertFalse(try XCTUnwrap(sent.first?.first).content.contains("私有内容"))
        XCTAssertTrue(store.actions.isEmpty)
        panel.editQuestion()
        XCTAssertFalse(panel.asking)
        XCTAssertEqual(panel.input.reference, ref)
        panel.removeText()
        XCTAssertEqual(panel.input.reference, ref)
        panel.input.reference = nil
        panel.question = "独立问题"
        panel.ask()
        for _ in 0..<100 where run.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(sent.count, 2)
        XCTAssertFalse(sent[1][1].hasImage)
        XCTAssertFalse(sent[1][1].content.contains("私有内容"))
        XCTAssertFalse(sent[1][1].content.contains("只比较"))
        panel.clear()
        XCTAssertTrue(panel.question.isEmpty)
        XCTAssertFalse(panel.asking)
    }

    func testSpokenInstructionSupplementsContextWithoutSending() async throws {
        let domain = "KoK.VoiceIntent.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = ActionWorkspace(store: ActionStore(defaults: defaults), run: ActionRun()) { XCTFail("尚未确认"); return nil }
        let action = GuidedAction.reply.template
        model.prepare(input: ActionInput(text: "是否可以提前交付？"), action: action, hint: nil)
        model.applySpokenIntent("先确认排期", warning: nil)
        XCTAssertEqual(model.input.text, "是否可以提前交付？")
        XCTAssertEqual(model.intent, "先确认排期")
        XCTAssertEqual(model.run.phase, .idle)
        model.prepare(input: ActionInput(), action: GuidedAction.think.template, hint: nil)
        model.applySpokenIntent("还不清楚要不要上线", warning: "核对")
        XCTAssertEqual(model.input.text, "还不清楚要不要上线")
        XCTAssertEqual(model.notice, "核对")
        XCTAssertEqual(model.intent, "")
        model.prepare(input: ActionInput(text: "原文"), action: nil, hint: nil)
        model.question = "要简洁"
        model.select(action, adHoc: true)
        XCTAssertEqual(model.intent, "要简洁")
        XCTAssertEqual(model.input.text, "原文")
        XCTAssertThrowsError(try ActionRun.questionMessages("  ", input: model.input))
        XCTAssertThrowsError(try ActionRun.questionMessages(String(repeating: "x", count: 4001), input: model.input))
    }

    func testPanelShortcutReusesCurrentMaterialsAndWaitsForConfirmation() async throws {
        let domain = "KoK.PanelShortcut.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = ActionStore(defaults: defaults)
        let summary = ActionStore.summaryTemplate
        let reply = GuidedAction.reply.template
        let local = KoKAction.local(.readText)
        for action in [summary, reply, local] { try store.save(action) }
        let panel = ActionWorkspace(store: store, run: ActionRun()) { XCTFail("面板内的按键不能直接发请求"); return nil }
        let ref = try ActionReference(data: picture())
        panel.prepare(input: .init(reference: ref), action: nil, hint: nil)
        panel.setText("原定周四下午开会")
        panel.question = "对照新邀请"
        panel.searching = true
        panel.ask()
        XCTAssertFalse(panel.asking)
        XCTAssertFalse(panel.stageShortcut(id: local.id))
        XCTAssertFalse(panel.stageShortcut(id: UUID()))
        XCTAssertTrue(panel.stageShortcut(id: nil))
        XCTAssertNil(panel.chosen)
        XCTAssertTrue(panel.stageShortcut(id: summary.id))
        XCTAssertEqual(panel.intent, "对照新邀请")
        panel.applySpokenIntent("重点看时间", warning: nil)
        XCTAssertTrue(panel.stageShortcut(id: summary.id))
        XCTAssertFalse(panel.stageShortcut(id: reply.id))
        XCTAssertEqual(panel.chosen, summary)
        XCTAssertTrue(panel.intent.contains("重点看时间"))
        XCTAssertEqual(panel.input.reference, ref)
        XCTAssertEqual(panel.input.text, "原定周四下午开会")
        XCTAssertEqual(panel.run.phase, .idle)
        panel.back()
        panel.input.reference = nil
        XCTAssertTrue(panel.stageShortcut(id: summary.id))
        XCTAssertEqual(panel.run.phase, .idle)
        panel.clear()
        panel.question = "整理一份出发清单"
        XCTAssertTrue(panel.stageShortcut(id: reply.id))
        XCTAssertEqual(panel.input.text, "整理一份出发清单")
        XCTAssertTrue(panel.intent.isEmpty)
    }

    private func picture() throws -> Data {
        let image = try ActionImage.sample(.readText)
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    func testSelectedBitmapUsesOnlyImageEvenWithCaptionOrPath() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setData(try picture(), forType: .png)
        item.setString("这个文件名不应上传", forType: .string)
        XCTAssertTrue(board.writeObjects([item]))
        let capture = SelectionProvider.read(from: board, forAction: true)
        XCTAssertNil(capture.text)
        XCTAssertNotNil(capture.image)
        XCTAssertNil(capture.failure)
        let input = ActionInput(capture: capture)
        XCTAssertTrue(input.text.isEmpty)
        let image = try XCTUnwrap(input.reference?.attachment)
        let request = try ActionRun.request(action: GuidedAction.screenshot.template, text: input.text, reference: image, intent: "会议在几点？")
        XCTAssertFalse(request[0].hasImage)
        XCTAssertTrue(request[0].content.contains("会议在几点？"))
        XCTAssertEqual(request[1].parts, [.text("请处理这张参考图。"), .image(image)])
        XCTAssertThrowsError(try ActionRun.request(action: GuidedAction.screenshot.template, text: "有文字但没图"))
        XCTAssertThrowsError(try ActionRun.request(action: .local(.readText), text: "", reference: image))
        XCTAssertThrowsError(try ActionRun.request(action: GuidedAction.prompt.template, text: "", reference: image, intent: String(repeating: "x", count: 4001)))
        XCTAssertNil(SelectionProvider.read(from: board, textOnly: true, forAction: true).image)
    }

    func testFinderFileIsSnapshottedAndMultipleFilesAreRejected() async throws {
        let board = NSPasteboard.withUniqueName()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: file) }
        let data = try picture()
        try data.write(to: file)
        XCTAssertTrue(board.writeObjects([file as NSURL]))
        let input = ActionInput(capture: SelectionProvider.read(from: board, forAction: true))
        XCTAssertTrue(input.text.isEmpty)
        try Data().write(to: file)
        XCTAssertEqual(input.reference?.data, data)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([file as NSURL, file as NSURL]))
        XCTAssertThrowsError(try ActionReference.read(board))
        XCTAssertThrowsError(try ActionReference(data: Data("oops".utf8)))
        XCTAssertThrowsError(try ActionReference(file: XCTUnwrap(URL(string: "https://example.invalid/image.png"))))
    }

    func testNoSendUntilConfirmedAndNoPrivateMaterialsInArchive() async throws {
        let domain = "KoK.ActionReference.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = ActionStore(defaults: defaults)
        for item in GuidedAction.allCases { try store.save(item.template) }
        let reloaded = ActionStore(defaults: defaults)
        XCTAssertEqual(reloaded.actions.compactMap(\.guidance), GuidedAction.allCases)
        let config = EngineConfig(id: UUID(), name: "模型", type: .openAICompatible, apiURL: "", apiKey: "", modelName: "test", isEnabled: true)
        var requests = [[ChatMessage]]()
        let run = ActionRun { messages, _ in
            requests.append(messages)
            return AsyncThrowingStream { $0.yield("草稿"); $0.finish() }
        }
        let model = ActionWorkspace(store: store, run: run, engine: { config })
        let ref = try ActionReference(data: picture())
        for action in store.actions {
            model.prepare(input: .init(reference: ref), action: nil, hint: nil)
            model.select(action)
            XCTAssertEqual(run.phase, .idle)
            model.intent = "本次私有意图"
            model.back()
            XCTAssertNotNil(model.input.reference)
            XCTAssertTrue(model.intent.isEmpty)
        }
        XCTAssertEqual(requests.count, 0)
        let reply = try XCTUnwrap(store.actions.first)
        model.select(reply)
        model.intent = "本次私有意图"
        model.execute(reply)
        for _ in 0..<50 where run.busy { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(run.complete)
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(requests[0][0].content.contains("本次私有意图"))
        XCTAssertTrue(requests[0][1].hasImage)
        model.revise()
        XCTAssertEqual(run.phase, .idle)
        XCTAssertEqual(model.input.reference, ref)
        XCTAssertEqual(model.intent, "本次私有意图")
        XCTAssertEqual(requests.count, 1)
        model.execute(reply)
        for _ in 0..<50 where run.busy { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(run.complete)
        let json = try store.exportData()
        for data in [json, try XCTUnwrap(defaults.data(forKey: ActionStore.storageKey))] {
            let raw = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(raw.contains("本次私有意图"))
            XCTAssertFalse(raw.contains(String(ref.attachment.base64.prefix(50))))
        }
        let restored = try store.previewImport(json)
        XCTAssertEqual(restored.compactMap(\.guidance), GuidedAction.allCases)
        XCTAssertTrue(restored.allSatisfy { !$0.isEnabled && $0.shortcut == nil })
        model.continueWithResult()
        XCTAssertNil(model.input.reference)
        XCTAssertEqual(model.input.text, "草稿")
        model.clear()
        XCTAssertTrue(model.intent.isEmpty)
    }

    func testReferenceOCRDoesNotAskForAnEngine() async throws {
        let domain = "KoK.ActionOCR.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let run = ActionRun { _, _ in
            XCTFail("不能发送图片")
            return AsyncThrowingStream { $0.finish() }
        }
        let model = ActionWorkspace(store: ActionStore(defaults: defaults), run: run) {
            XCTFail("不应读取模型设置")
            return nil
        }
        model.prepare(input: .init(reference: try ActionReference(data: picture())), action: nil, hint: nil)
        model.execute(.local(.readText), adHoc: true)
        for _ in 0..<500 where run.busy { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(run.complete)
        XCTAssertTrue(run.output.contains("Design"))
        model.back()
        XCTAssertNotNil(model.input.reference)
        model.clear()
        XCTAssertNil(model.input.reference)
        XCTAssertNil(run.imageInput)
    }
}
