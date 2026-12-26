//
//  SettingsStructureTests.swift
//  KoKTests
//
//  设置分五页：通用设置 / 权限及偏好 / 模型配置 / 高级 / 个人数据。
//

import XCTest

final class SettingsStructureTests: XCTestCase {

    func testFiveTabsInTheAgreedOrder() {
        XCTAssertEqual(
            SettingsTab.allCases,
            [.general, .permissions, .models, .advanced, .personal],
            "侧栏只留这五个入口，顺序按约定"
        )
    }

    func testTabTitles() {
        XCTAssertEqual(SettingsTab.general.title, "通用设置")
        XCTAssertEqual(SettingsTab.permissions.title, "权限及偏好")
        XCTAssertEqual(SettingsTab.models.title, "模型配置")
        XCTAssertEqual(SettingsTab.advanced.title, "高级")
        XCTAssertEqual(SettingsTab.personal.title, "个人数据")
    }

    func testEveryTabHasIcon() {
        for tab in SettingsTab.allCases {
            XCTAssertFalse(tab.iconName.isEmpty)
        }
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
