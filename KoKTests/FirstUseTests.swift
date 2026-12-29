//
//  FirstUseTests.swift
//  KoKTests
//
//  首次使用的三条硬约束：
//  1. 每个状态只有一个主下一步，示例等待用户按回车；
//  2. 选中翻译、听写、追问都能被看见，但不在引导里额外申请权限；
//  3. 权限只在实际使用时请求，数据去向跟当前选用的服务一致。
//
//  这些用例只验证纯文案/状态模型和空态渲染，不读取真实设置，不触发网络、剪贴板或权限。
//

import XCTest
import AppKit
import SwiftUI

@MainActor
final class FirstUseTests: XCTestCase {

    // MARK: - 首次引导

    func testOnboardingChoosesOnePrimaryStepForEachServiceState() {
        let needsService = OnboardingCopy.plan(hasService: false)
        XCTAssertEqual(needsService.primaryAction, .addService)
        XCTAssertEqual(needsService.title, "先添加一个翻译服务")
        XCTAssertEqual(needsService.primaryTitle, "添加服务")
        XCTAssertTrue(needsService.detail.contains("添加或启用"))

        let ready = OnboardingCopy.plan(hasService: true)
        XCTAssertEqual(ready.primaryAction, .trySample)
        XCTAssertEqual(ready.title, "先试一句翻译")
        XCTAssertEqual(ready.primaryTitle, "打开示例")
    }

    func testOnboardingSampleWaitsForExplicitSendAndNamesDestination() {
        XCTAssertEqual(OnboardingCopy.plan(hasService: true, canChat: false).primaryAction, .dismiss)
        let detail = OnboardingCopy.plan(hasService: true).detail
        XCTAssertTrue(detail.contains("输入框"))
        XCTAssertTrue(detail.contains("按回车"))
        XCTAssertTrue(detail.contains("当前对话服务"))
        XCTAssertFalse(detail.contains("自动发送"))
        XCTAssertFalse(detail.contains("后台发送"))
        XCTAssertFalse(detail.contains("剪贴板"))
    }

    func testPermissionCopyIsOnDemandAndSkippable() {
        let note = OnboardingCopy.permissionNote
        XCTAssertTrue(note.contains("实际使用时"))
        XCTAssertTrue(note.contains("可先跳过"))
        XCTAssertFalse(note.contains("请先授权"))
        XCTAssertFalse(note.contains("必须授权"))
    }

    func testOnboardingHintsTrackLiveShortcutState() {
        XCTAssertEqual(
            OnboardingCopy.translateHint(shortcut: "⌘2", conflicted: false),
            "选中文字按 ⌘2 翻译"
        )
        XCTAssertNil(OnboardingCopy.translateHint(shortcut: "⌘2", conflicted: true))
        XCTAssertNil(OnboardingCopy.translateHint(shortcut: nil, conflicted: false))
        XCTAssertNil(OnboardingCopy.translateHint(shortcut: "未设置", conflicted: false))

        let dictation = OnboardingCopy.dictationHint(shortcut: "Fn", enabled: true)
        XCTAssertTrue(dictation.contains("Fn"))
        XCTAssertTrue(dictation.contains("听写"))
        XCTAssertTrue(OnboardingCopy.dictationHint(shortcut: "Fn", enabled: false).contains("未启用"))

        // 快捷键被占用时仍然保留原来的两条补救路径。
        XCTAssertEqual(OnboardingCopy.occupiedShortcutHint, "选中翻译的快捷键被占用。")
        XCTAssertEqual(OnboardingCopy.missingShortcutHint, "选中翻译还没有快捷键。")
        XCTAssertEqual(OnboardingCopy.swapShortcutTitle("⌥1"), "换成 ⌥1")
        XCTAssertEqual(OnboardingCopy.openShortcutSettingsTitle, "设置快捷键")
    }

    func testUsageHintSurfacesSelectionTranslationDictationAndFollowUp() {
        let full = OnboardingCopy.usageHint(
            translation: OnboardingCopy.translateHint(shortcut: "⌘2", conflicted: false),
            dictation: OnboardingCopy.dictationHint(shortcut: "Fn", enabled: true)
        )
        XCTAssertTrue(full.contains("选中文字"))
        XCTAssertTrue(full.contains("听写"))
        XCTAssertTrue(full.contains("追问"))
        XCTAssertTrue(full.contains(OnboardingCopy.followUpHint))

        // 快捷键冲突时由补救入口接手，不在使用提示里重复出现翻译这一项。
        let conflict = OnboardingCopy.usageHint(
            translation: nil,
            dictation: OnboardingCopy.dictationHint(shortcut: "Fn", enabled: true)
        )
        XCTAssertTrue(conflict.contains("听写"))
        XCTAssertTrue(conflict.contains("追问"))
        XCTAssertFalse(conflict.contains("选中文字"))
        XCTAssertEqual(OnboardingCopy.usageHeading, "以后还可以")
    }

    // MARK: - 面板空态

    func testPanelStartWithoutServiceOffersOnlyServiceSelection() {
        let copy = PanelStartCopy.make(needsService: true, asking: false)
        XCTAssertEqual(copy.title, "还没有可用的服务")
        XCTAssertEqual(copy.actionTitle, "选择服务")
        XCTAssertTrue(copy.instruction?.contains("添加或启用") == true)
        XCTAssertNil(copy.privacyNote)
        XCTAssertEqual(copy, PanelStartCopy.make(needsService: true, asking: true))
    }

    func testPanelStartTypedSampleAlsoExplainsHoldToTalk() {
        XCTAssertTrue(PanelStartCopy.make(needsService: false, asking: true, autoSend: false).instruction!.contains("核对"))
        let copy = PanelStartCopy.make(needsService: false, asking: true)
        XCTAssertTrue(copy.instruction!.contains("松开自动发送"))
        XCTAssertEqual(copy.title, "输入问题，或按住说话")
        XCTAssertFalse(copy.title.contains("语音提问"))
        XCTAssertNil(copy.actionTitle)
        XCTAssertTrue(copy.instruction?.contains("按回车") == true)
        XCTAssertTrue(copy.instruction?.contains("按住快捷键") == true)
        XCTAssertTrue(copy.instruction?.contains("选中文字") == true)

        let privacy = copy.privacyNote ?? ""
        XCTAssertTrue(privacy.contains("用到时"))
        XCTAssertTrue(privacy.contains("语音交给所选识别服务"))
        XCTAssertTrue(privacy.contains("发送的文字交给当前对话服务"))
        XCTAssertFalse(privacy.contains("请先授权"))
    }

    func testPanelStartTranslateNamesPermissionAndDestination() {
        let copy = PanelStartCopy.make(needsService: false, asking: false)
        XCTAssertEqual(copy.title, "翻译选中文字")
        XCTAssertNil(copy.actionTitle)
        XCTAssertTrue(copy.instruction?.contains("快捷键") == true)

        let privacy = copy.privacyNote ?? ""
        XCTAssertTrue(privacy.contains("辅助功能"))
        XCTAssertTrue(privacy.contains("用到时"))
        XCTAssertTrue(privacy.contains("可先跳过"))
        XCTAssertTrue(privacy.contains("选中的文字交给当前翻译服务"))
    }

    // MARK: - 渲染冒烟

    func testPanelStartRendersAllStatesWithoutOpeningSettings() {
        var openedSettings = false
        let states: [(needsService: Bool, asking: Bool)] = [
            (true, false), (true, true), (false, true), (false, false)
        ]
        for state in states {
            let view = PanelStartView(
                needsService: state.needsService,
                asking: state.asking,
                shortcut: "⌘3",
                openSettings: { openedSettings = true }
            )
            .frame(width: 460, height: 180)
            .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            XCTAssertNotNil(renderer.nsImage, "面板空态渲染失败：\(state)")
        }
        XCTAssertFalse(openedSettings)
    }
}
