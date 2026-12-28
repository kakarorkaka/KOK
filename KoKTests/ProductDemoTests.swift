import AppKit
import SwiftUI
import XCTest

/// Render only synthetic copy. No screen recording, clipboard or model request is needed.
@MainActor
final class ProductDemoTests: XCTestCase {
    private static var retained: [NSView] = []

    func testTranslationToQuestion() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let vm = ChatViewModel(resultStore: ResultStore(directory: temp),
                               conversationStore: ConversationStore(directory: temp.appendingPathComponent("chat")))
        defer { try? FileManager.default.removeItem(at: temp) }
        vm.usageRecorder = { _, _, _ in }
        let engines = vm.engineManager
        let old = (engines.providers, engines.selectedEngineId, engines.chatEngineId)
        defer { (engines.providers, engines.selectedEngineId, engines.chatEngineId) = old }
        let service = ProviderModel(id: UUID(), name: "KoK 内置", modelName: "preview", isEnabled: true)
        engines.providers = [Provider(id: UUID(), name: "KoK", type: .openAICompatible,
            apiURL: "https://example.invalid", apiKey: "preview", isEnabled: true, models: [service])]
        engines.selectedEngineId = service.id
        engines.chatEngineId = service.id
        let source = "Can we move the meeting up to Friday?"
        let translation = "我们能把会议提前到周五吗？"
        let question = "move up 是提前还是推迟？"
        let reply = "这里是“提前”。move up 表示把时间往前挪；如果要推迟，可以说 push back。"
        vm.direction = .auto
        vm.messages = []
        vm.transformStreamProvider = { _, _, _ in
            AsyncThrowingStream { $0.yield(translation); $0.finish() }
        }
        vm.chatStreamProvider = { _, _ in
            AsyncThrowingStream { $0.yield(reply); $0.finish() }
        }
        XCTAssertTrue(vm.runTransform(text: source, action: .translate))
        try await settle(vm)
        XCTAssertEqual(vm.displayedMessages.last?.content, translation)
        try render(vm, "translation", 480, 240)
        vm.askAboutCurrentCard()
        XCTAssertEqual(vm.activeAction, .chat)
        for length in [0, 4, 8, question.count] {
            vm.input = String(question.prefix(length))
            try render(vm, "question-\(length)", 460, 420)
        }
        XCTAssertTrue(vm.send())
        try await settle(vm)
        XCTAssertEqual(vm.displayedMessages.last?.content, reply)
        try render(vm, "ask", 460, 420)
    }

    private func settle(_ vm: ChatViewModel) async throws {
        for _ in 0..<100 where vm.isStreaming { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(vm.isStreaming)
    }

    private func render(_ vm: ChatViewModel, _ name: String, _ width: CGFloat, _ height: CGFloat) throws {
        guard let dir = ProcessInfo.processInfo.environment["KOK_PREVIEW_DIR"] else { return }
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let view = ChatView(viewModel: vm).environment(\.colorScheme, .light)
            .frame(width: width, height: height)
        let host = NSHostingView(rootView: view)
        Self.retained.append(host)
        host.appearance = NSAppearance(named: .aqua)
        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: url.appendingPathComponent(name + ".png"))
    }
}
