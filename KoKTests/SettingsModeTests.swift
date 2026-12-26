//
//  SettingsModeTests.swift
//  KoKTests
//
//  设置的两层结构：极简只显示一页；全部设置按「模型 / 我的数据 / 高级」分三页。
//

import XCTest

final class SettingsModeTests: XCTestCase {

    func testSimpleModeShowsOnlyTheSimplePage() {
        XCTAssertEqual(SettingsTab.visibleTabs(showAll: false), [.simple])
    }

    func testFullModeKeepsModelProfileAdvanced() {
        XCTAssertEqual(
            SettingsTab.visibleTabs(showAll: true),
            [.model, .profile, .advanced],
            "全部设置按「模型 / 我的数据 / 高级」分三页，一个入口都不能少"
        )
    }

    func testModelPageIsTheOnlyPlaceForModels() {
        // 模型只有两类：大语言模型和语音模型，都收在「模型」页；
        // 通用 / 语音 / 服务三个旧入口已经不存在，避免同一件事散在多处。
        XCTAssertEqual(SettingsTab.allCases, [.simple, .model, .profile, .advanced])
        XCTAssertEqual(SettingsTab.model.title, "模型")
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
