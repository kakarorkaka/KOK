//
//  SettingsStructureTests.swift
//  KoKTests
//
//  设置分五页：通用 / 权限 / 服务 / 高级 / 历史与词典；
//  翻译与语音输入另有快捷任务入口，旧页签路由保持不变。
//

import AppKit
import XCTest

@MainActor
final class SettingsStructureTests: XCTestCase {
    // 与应用的单例同寿命，但不触碰真实设置窗口的路由。
    private static let testRouter = SettingsRouter()

    func testPracticeCanNeverWriteToAChangedField() {
        let practice = VoicePractice.shared
        let first = UUID(), next = UUID()
        defer { practice.blur(next) }
        var received: [String] = []
        practice.focus(first) { received.append($0) }
        practice.deliver("第一次", to: first)
        practice.blur(first)
        practice.deliver("离开后", to: first)
        practice.focus(next) { received.append($0) }
        practice.blur(first)
        practice.deliver("旧请求", to: first)
        practice.deliver("第二次", to: next)
        XCTAssertEqual(received, ["第一次", "第二次"])
    }

    func testScreenshotsCannotReadUserHistory() {
        XCTAssertTrue(KoKStorage.isTesting)
        let base = URL(fileURLWithPath: "/fake-user/Library/Application Support")
        XCTAssertFalse(KoKStorage.directory(in: base).path.hasPrefix(base.path))
    }

    func testFiveTabsInTheAgreedOrder() {
        XCTAssertEqual(
            SettingsTab.allCases,
            [.general, .models, .permissions, .personal, .advanced],
            "五个旧页签保持原样；快捷任务入口另由 SettingsTask 提供"
        )
    }

    func testTabTitles() {
        XCTAssertEqual(SettingsTab.general.title, "通用")
        XCTAssertEqual(SettingsTab.permissions.title, "权限与隐私")
        XCTAssertEqual(SettingsTab.models.title, "AI 服务")
        XCTAssertEqual(SettingsTab.advanced.title, "高级")
        XCTAssertEqual(SettingsTab.personal.title, "历史与词典")
    }

    func testEveryTabHasIcon() {
        var seen = Set<String>()
        for tab in SettingsTab.allCases {
            XCTAssertTrue(seen.insert(tab.iconName).inserted)
            XCTAssertFalse(tab.iconName.hasSuffix(".fill"))
            XCTAssertNotNil(NSImage(systemSymbolName: tab.iconName, accessibilityDescription: nil), tab.title)
        }
    }

    // MARK: - 快捷任务入口

    func testActionsKeepTranslationAndVoiceInputReachable() async {
        XCTAssertEqual(SettingsTask.navigation, [.actions, .discover])
        XCTAssertEqual(SettingsTask.voiceInput.parent, .voiceInput)
        XCTAssertEqual(SettingsSidebarEntry.preferences.map(\.title),
                       ["通用", "语音", "AI 服务", "历史与词典", "权限与隐私", "高级"])
        XCTAssertEqual(SettingsTask.translation.parent, .actions)
        XCTAssertEqual(SettingsRouter().task, .actions)
        XCTAssertEqual(SettingsTask.discover.title, "发现")
        XCTAssertEqual(SettingsTask.actions.title, "我的动作")
        XCTAssertEqual(SettingsTask.translation.title, "翻译")
        XCTAssertEqual(SettingsTask.voiceInput.title, "语音")
    }

    func testQuickTaskIconsAreDistinctValidSymbols() {
        let tabIcons = Set(SettingsTab.allCases.map(\.iconName))
        var seen = Set<String>()
        for task in SettingsTask.allCases {
            XCTAssertTrue(seen.insert(task.iconName).inserted)
            XCTAssertFalse(tabIcons.contains(task.iconName), task.title)
            XCTAssertFalse(task.iconName.hasSuffix(".fill"))
            XCTAssertNotNil(NSImage(systemSymbolName: task.iconName, accessibilityDescription: nil), task.title)
        }
    }

    func testLegacyTabRouteLeavesQuickTaskEvenWhenTabIsUnchanged() {
        let router = Self.testRouter
        router.tab = .models
        router.task = .voiceInput

        XCTAssertEqual(router.tab, .models)
        XCTAssertEqual(router.task, .voiceInput)

        // 面板错误条重新指向「AI 服务」：值没变也必须离开任务页。
        router.tab = .models
        XCTAssertEqual(router.tab, .models)
        XCTAssertNil(router.task)

        router.task = .translation
        router.tab = .general
        XCTAssertEqual(router.tab, .general)
        XCTAssertNil(router.task)
    }

    func testOpeningQuickTaskKeepsLegacyTabForReturn() {
        let router = Self.testRouter
        router.tab = .permissions
        router.task = .translation

        XCTAssertEqual(router.tab, .permissions)
        XCTAssertEqual(router.task, .translation)

        router.task = nil
        XCTAssertEqual(router.tab, .permissions)
    }

    // MARK: - 现在用的模型（人话）

    func testVoiceRecognitionNamesAreHumanReadable() {
        XCTAssertTrue(ModelSummary.voiceRecognitionName(.builtinHyASR).contains("内置"))
        XCTAssertTrue(ModelSummary.voiceRecognitionName(.tencentHyASR).contains("腾讯云"))
        XCTAssertTrue(ModelSummary.voiceRecognitionName(.system).contains("本机"))
        XCTAssertFalse(ModelSummary.voiceRecognitionName(.builtinHyASR).contains("engine_model_type"))
    }

    func testBuiltInNeverExposesUpstreamModelName() {
        // 内置服务的上游模型名（DeepSeek Flash / 混元 ASR）不该出现在界面上。
        let asr = ModelSummary.voiceRecognitionName(.builtinHyASR)
        XCTAssertEqual(asr, "KoK 内置")
        XCTAssertFalse(asr.contains("混元"))
        XCTAssertFalse(asr.contains("ASR"))

        let engine = ModelSummary.engineLine(name: "deepseek-flash", providerName: "DeepSeek", isBuiltIn: true)
        XCTAssertEqual(engine.value, "KoK 内置")
        XCTAssertFalse(engine.value.contains("deepseek"))
        XCTAssertFalse(engine.value.contains("DeepSeek"))
        XCTAssertTrue(engine.subtitle?.contains("可更换") == true)
    }

    func testCustomProviderStillShowsItsOwnName() {
        let engine = ModelSummary.engineLine(name: "deepseek-flash", providerName: "DeepSeek", isBuiltIn: false)
        XCTAssertEqual(engine.value, "deepseek-flash")
        XCTAssertEqual(engine.subtitle, "DeepSeek")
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
        XCTAssertTrue(line.subtitle.contains("AI 服务"))
    }

    // MARK: - 任务页上的服务说明

    func testServiceSelectionNameKeepsBuiltInProviderQuiet() {
        XCTAssertEqual(
            ModelSummary.serviceName(engineName: "deepseek-flash", providerName: "KoK 内置", isBuiltIn: true),
            "KoK 内置"
        )
        XCTAssertEqual(
            ModelSummary.serviceName(engineName: "DeepSeek", providerName: "DeepSeek", isBuiltIn: false),
            "DeepSeek"
        )
        XCTAssertEqual(
            ModelSummary.serviceName(engineName: "gpt-4o", providerName: "OpenAI", isBuiltIn: false),
            "OpenAI · gpt-4o"
        )
        XCTAssertEqual(
            ModelSummary.serviceName(engineName: "自定义模型", providerName: nil, isBuiltIn: false),
            "自定义模型"
        )
    }

    func testVoiceRecognitionSelectionExplainsWhereAudioGoes() {
        let builtIn = ModelSummary.voiceRecognitionSelection(.builtinHyASR)
        XCTAssertEqual(builtIn.value, "KoK 内置")
        XCTAssertEqual(builtIn.subtitle, "录音直传腾讯云")

        let system = ModelSummary.voiceRecognitionSelection(.system)
        XCTAssertEqual(system.value, "系统识别")
        XCTAssertEqual(system.subtitle, "由 macOS 处理")

        let tencent = ModelSummary.voiceRecognitionSelection(.tencentHyASR)
        XCTAssertTrue(tencent.value.contains("腾讯云"))
        XCTAssertTrue(tencent.value.contains("你的账号"))
        XCTAssertEqual(tencent.subtitle, "录音直传腾讯云")
    }

    func testVoiceCleanupValueShowsOffFollowAndCustomService() {
        XCTAssertEqual(
            ModelSummary.voiceCleanupValue(polished: false, followsChat: false, engineName: "整理模型"),
            "关闭"
        )
        XCTAssertEqual(
            ModelSummary.voiceCleanupValue(polished: true, followsChat: true, engineName: "整理模型"),
            "跟随提问"
        )
        XCTAssertEqual(
            ModelSummary.voiceCleanupValue(polished: true, followsChat: false, engineName: "整理模型"),
            "整理模型"
        )
    }
}
