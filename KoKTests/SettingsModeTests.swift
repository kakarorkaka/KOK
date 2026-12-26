//
//  SettingsModeTests.swift
//  KoKTests
//
//  设置的两层结构：极简只显示一页；全部设置保留原来五个入口，一个都不删。
//

import XCTest

final class SettingsModeTests: XCTestCase {

    func testSimpleModeShowsOnlyTheSimplePage() {
        XCTAssertEqual(SettingsTab.visibleTabs(showAll: false), [.simple])
    }

    func testFullModeKeepsAllFiveEntries() {
        XCTAssertEqual(
            SettingsTab.visibleTabs(showAll: true),
            [.general, .voice, .engine, .profile, .advanced],
            "全部设置模式不能少任何一个入口，否则老用户会找不到东西"
        )
    }

    func testEveryTabHasTitleAndIcon() {
        for tab in SettingsTab.allCases {
            XCTAssertFalse(tab.title.isEmpty)
            XCTAssertFalse(tab.iconName.isEmpty)
        }
    }

    func testSimpleTabIsNotPartOfFullMode() {
        XCTAssertFalse(SettingsTab.visibleTabs(showAll: true).contains(.simple))
    }

    // MARK: - 现在用的模型（人话）

    func testVoiceRecognitionNamesAreHumanReadable() {
        XCTAssertTrue(ModelSummary.voiceRecognitionName(.builtinHyASR).contains("内置"))
        XCTAssertTrue(ModelSummary.voiceRecognitionName(.tencentHyASR).contains("腾讯云"))
        XCTAssertTrue(ModelSummary.voiceRecognitionName(.system).contains("本机"))
        XCTAssertFalse(ModelSummary.voiceRecognitionName(.builtinHyASR).contains("engine_model_type"))
    }

    private func engine(_ name: String) -> EngineConfig {
        EngineConfig(
            id: UUID(),
            name: name,
            type: .openAICompatible,
            apiURL: "https://example.com",
            apiKey: "",
            modelName: name,
            isEnabled: true
        )
    }

    func testUnifiedModelShowsOneName() {
        let chat = engine("KoK 闪速")
        let line = ModelSummary.aiLine(chat: chat, translate: chat, cleanup: chat)
        XCTAssertEqual(line.value, "KoK 闪速")
        XCTAssertTrue(line.subtitle.contains("都用它"))
    }

    func testDifferentModelsAreListedSeparately() {
        let chat = engine("对话模型")
        let translate = engine("翻译模型")
        let cleanup = engine("整理模型")
        let line = ModelSummary.aiLine(chat: chat, translate: translate, cleanup: cleanup)
        XCTAssertTrue(line.subtitle.contains("对话：对话模型"))
        XCTAssertTrue(line.subtitle.contains("翻译：翻译模型"))
        XCTAssertTrue(line.subtitle.contains("语音整理：整理模型"))
    }

    func testMissingChatModelSaysWhatToDo() {
        let line = ModelSummary.aiLine(chat: nil, translate: nil, cleanup: nil)
        XCTAssertTrue(line.value.contains("还没有"))
        XCTAssertTrue(line.subtitle.contains("服务"))
    }
}
