import AppKit
import SwiftUI
import AVFoundation
import Speech
import XCTest

@MainActor
final class AppearanceAndGuideTests: XCTestCase {
    func testVoiceGrantOnlyRoutesToRequiredPaneAndAsksForMicFirst() {
        for speech in [SFSpeechRecognizerAuthorizationStatus.denied, .restricted] {
            XCTAssertNil(Permissions.voiceGrantTarget(microphone: .authorized, speech: speech, needsSpeech: false))
            XCTAssertNil(Permissions.voiceGrantTarget(microphone: .notDetermined, speech: speech))
            XCTAssertEqual(Permissions.voiceGrantTarget(microphone: .authorized, speech: speech), .speechRecognition)
            XCTAssertEqual(Permissions.voiceGrantTarget(microphone: .denied, speech: speech), .microphone)
        }
    }

    func testSystemAppearanceIsInheritedAndUnknownValuesRecover() throws {
        let suite = "KoKTests-appearance-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(KOKAppearance.saved(in: defaults).name)
        defaults.set("obsolete", forKey: KOKAppearance.key)
        XCTAssertEqual(KOKAppearance.saved(in: defaults), .system)
        for (mode, expected) in [(KOKAppearance.dark, NSAppearance.Name.darkAqua), (.light, .aqua)] {
            defaults.set(mode.rawValue, forKey: KOKAppearance.key)
            XCTAssertEqual(KOKAppearance.saved(in: defaults).name, expected)
        }
    }

    func testGuideDoesNotDiscardDraftOrInterruptWork() async {
        let vm = ChatViewModel()
        vm.transformStreamProvider = { _, _, _ in XCTFail("不能出站"); return AsyncThrowingStream { $0.finish() } }
        vm.input = "草稿"
        XCTAssertFalse(vm.startGuideSample())
        XCTAssertEqual(vm.input, "草稿")
        vm.input = ""
        vm.isListening = true
        XCTAssertFalse(vm.startGuideSample())
        vm.isListening = false
        vm.isTranscribing = true
        XCTAssertFalse(vm.startGuideSample())
        vm.isTranscribing = false
        vm.isStreaming = true
        XCTAssertFalse(vm.startGuideSample())
        vm.isStreaming = false
        vm.context = SelectionProvider.Capture(text: "尚未发送的上下文")
        XCTAssertFalse(vm.startGuideSample())
        XCTAssertEqual(vm.context?.text, "尚未发送的上下文")
    }

    func testGuideOnlyTranslatesFixedSampleWithoutWriteBack() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vm = ChatViewModel(resultStore: ResultStore(directory: directory),
                               conversationStore: ConversationStore(directory: directory.appendingPathComponent("chat")))
        let manager = vm.engineManager
        let previous = (manager.providers, manager.selectedEngineId, manager.chatEngineId)
        defer { (manager.providers, manager.selectedEngineId, manager.chatEngineId) = previous }
        let model = ProviderModel(id: UUID(), name: "离线翻译", modelName: "test", isEnabled: true)
        manager.providers = [Provider(id: UUID(), name: "测试", type: .deepL,
                                      apiURL: "https://example.invalid", apiKey: "test", isEnabled: true, models: [model])]
        manager.selectedEngineId = model.id
        manager.chatEngineId = nil
        vm.usageRecorder = { _, _, _ in }
        vm.captureTranslation = { XCTFail("示例不应读取选区"); return .init() }
        var calls = 0
        vm.transformStreamProvider = { action, config, text in
            calls += 1
            XCTAssertEqual(action, .translate)
            XCTAssertEqual(text, "AI where you work.")
            XCTAssertEqual(config.id, model.id)
            return AsyncThrowingStream { $0.yield("工作中的 AI"); $0.finish() }
        }
        XCTAssertTrue(vm.startGuideSample())
        for _ in 0..<100 where vm.isStreaming { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(vm.isStreaming)
        XCTAssertNil(vm.captureHadSelection)
        let card = try XCTUnwrap(vm.messages.last)
        XCTAssertEqual(card.content, "工作中的 AI")
        XCTAssertFalse(card.canReplaceSource)
        XCTAssertTrue(vm.input.isEmpty)
    }

    private static var hosts: [NSView] = []

    func testGeneralSettingsInBothAppearances() throws {
        let router = SettingsRouter.shared
        let original = (router.tab, router.task)
        defer { router.tab = original.0; router.task = original.1 }
        router.tab = .general
        for mode in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: SettingsView().environment(\.colorScheme, mode).frame(width: 940, height: 650))
            Self.hosts.append(host)
            host.appearance = NSAppearance(named: mode == .dark ? .darkAqua : .aqua)
            host.frame = NSRect(x: 0, y: 0, width: 940, height: 650)
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            XCTAssertEqual(rep.size, host.bounds.size)
            if let folder = ProcessInfo.processInfo.environment["KOK_PREVIEW_DIR"] {
                let path = URL(fileURLWithPath: folder).appendingPathComponent("general-\(mode).png")
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: path)
            }
        }
    }
}
