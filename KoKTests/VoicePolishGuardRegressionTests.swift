import XCTest

@MainActor
final class VoicePolishGuardRegressionTests: XCTestCase {
    private func check(_ source: String, _ draft: String) -> VoicePolishGuardResult {
        VoicePolishGuard.inspect(raw: source, polished: draft, level: .standard)
    }

    func testKeepsQuantitiesInOrderWithUnitsAndNoNewAmounts() {
        for (source, draft) in [
            ("请尽快支付这个项目的尾款。", "请尽快支付这个项目的尾款 50 元。"),
            ("两批货数量分别是 20 和 40。", "两批货数量分别是 40 和 20。"),
            ("分别给两组 3 和 3 份。", "分别给两组 3 份。"),
            ("现在是 -3 度。", "现在是 3 度。"),
            ("还需要 20 分钟。", "还需要 20 天。"),
            ("发票上写了 100 元。", "发票上写了 100 美元。"),
            ("请准备两份文件。", "请准备两页文件。"),
            ("项目分成三个阶段。", "项目分成两个阶段。"),
            ("首付百分之三十。", "首付百分之二十。"),
            ("价格是 88.5 元。", "价格是 88.50 万元。")
        ] {
            XCTAssertFalse(check(source, draft).passed, source)
        }
    }

    func testSequentialListNumbersAreFormattingButCannotReplaceFacts() {
        let list = check("先复核合同，再支付 500 元。", "1. 复核合同\n2. 支付 500 元")
        XCTAssertTrue(list.passed, list.summary)
        XCTAssertFalse(check("给两批客户各寄 1 和 2 份。", "1. 给两批客户\n2. 各寄一份").passed)
        XCTAssertFalse(check("预算不变，确认后付款。", "1.5 万元预算不变，确认后付款。").passed)
        XCTAssertFalse(check("先复核合同，再支付尾款。", "1. 复核合同\n2. 支付 500 元尾款").passed)
    }

    func testListOrdinalNextToWeekdayIsNotAQuantity() {
        let source = "这个迭代啊有三件事，第一先确认交互，第二把导出的问题修一下，第三周五之前再约一次评审。"
        let list = "这个迭代有三件事：\n1. 先确认交互\n2. 把导出的问题修一下\n3. 周五之前再约一次评审"
        XCTAssertTrue(check(source, list).passed)
        XCTAssertFalse(check(source, list.replacingOccurrences(of: "周五", with: "周四")).passed)
        XCTAssertFalse(check(source, list.replacingOccurrences(of: "三件", with: "四件")).passed)
    }

    func testAllowsRepeatedDayAndDictionarySpelling() {
        XCTAssertTrue(check("周五再看反馈，周五看完再决定。", "周五再看反馈，看完再决定。").passed)
        XCTAssertFalse(check("周五再看反馈，周六看完再决定。", "周五再看反馈，看完再决定。").passed)
        let result = VoicePolishGuard.inspect(raw: "FN 点按开始。", polished: "Fn 点按开始。", level: .standard, terms: ["Fn"])
        XCTAssertTrue(result.passed, result.summary)
    }

    func testJoiningWordsRequiresAnActualDictionaryMatch() {
        let source = "把 Load user profile 这个函数加上检查。"
        let output = "把 loadUserProfile 这个函数加上检查。"
        let terms = ["loadUserProfile", "loadUserProfiles", "DeepSeek"]
        func passes(_ raw: String, _ draft: String) -> Bool {
            VoicePolishGuard.inspect(raw: raw, polished: draft, level: .standard, terms: terms).passed
        }
        XCTAssertTrue(passes(source, output))
        XCTAssertFalse(check(source, output).passed)
        XCTAssertFalse(passes(source, "把这个函数加上检查。"))
        XCTAssertFalse(passes(source, "把 loadUserProfiles 这个函数加上检查。"))
        XCTAssertFalse(passes("把 Load, user profile 这个函数加上检查。", output))
        XCTAssertFalse(passes("把 loadUserProfile 和 loadUserProfiles 加上检查。", output))
    }

    func testClockAndDayChangesAreCaughtInChineseToo() {
        for (source, draft) in [
            ("下午三点开会", "下午四点开会。"),
            ("下午三点开会", "下午三点半开会。"),
            ("下周四下午复盘", "下周三下午复盘。"),
            ("明天上午去取件", "明天下午去取件。"),
            ("今天把报告发给我", "明天把报告发给我。"),
            ("请给我三小时", "请给我三分钟。")
        ] {
            XCTAssertFalse(check(source, draft).passed, source)
        }
    }

    func testEquivalentUnitsAndTimeFormattingAreAccepted() {
        for (source, draft) in [
            ("星期五下午三点半开会", "周五下午 3:30 开会。"),
            ("明早九点半我在楼下等你，别迟到。", "明早 9:30 我在楼下等你，别迟到。"),
            ("请提前十分钟到", "请提前 10 分钟到。"),
            ("尾款从百分之三十调整到百分之二十", "尾款从 30% 调整到 20%。"),
            ("下周一三点在三楼开会", "下周一 3 点在 3 楼开会。"),
            ("三十万元，十个工作日内支付", "30 万元，10 个工作日内支付。"),
            ("这次有一点慢，等了一点二秒", "这次有点慢，等了 1.2 秒。"),
            ("上涨百分之三点五", "上涨 3.5%。"),
            ("预算是 1,000 元", "预算是 1000 元。")
        ] {
            let result = check(source, draft)
            XCTAssertTrue(result.passed, source + " " + result.summary)
        }
    }

    func testPreservesNegativeIntentAndWhichActionItQualifies() {
        for (source, draft) in [
            ("别迟到，记得带电脑。", "迟到，记得带电脑。"),
            ("周五只跑测试，不发布。", "周五只跑测试，发布。"),
            ("暂时不需要改", "暂时需要改。"),
            ("还没确认付款", "已经确认付款。"),
            ("先跑测试，不要发布。", "先不要跑测试，发布。"),
            ("不跑测试，先发布。", "跑测试，先发布。"),
            ("问题还没解决。", "问题已经解决。"),
            ("Please test, do not deploy.", "Please do not test, deploy.")
        ] {
            XCTAssertTrue(check(source, draft).violations.contains(.changedNegation), source)
        }
        for (source, draft) in [
            ("能不能明天开会", "明天能否开会？"),
            ("是不是有问题", "是否有问题？"),
            ("请分别发布两个版本", "请发布两个版本。"),
            ("不要删除文件", "请勿移除文件。"),
            ("Don't send it.", "Do not send it.")
        ] {
            let result = check(source, draft)
            XCTAssertTrue(result.passed, result.summary)
        }
    }

    func testRejectsChangedIdentifiersAndAddedAcronymsHiddenInWords() {
        for (source, draft) in [
            ("调用 loadUserProfile", "调用 loaduserprofile。"),
            ("改一下 rapid 接口", "改一下 rapid API 接口。"),
            ("地址是 https://example.com/doc/vA", "地址是 https://example.com/doc/va。"),
            ("请发给 abc@example.com", "请发给 bc@example.com。"),
            ("请将开关 --safe 设置好", "请将开关 --fast 设置好。")
        ] {
            XCTAssertFalse(check(source, draft).passed, source)
        }
    }

    func testRejectsAnswerWrappersTranslationsAndEmptyOutput() {
        for (source, draft) in [
            ("在本周发出评审稿", "整理结果：在本周发出评审稿。"),
            ("请你确认我们的会议议程。", "我已帮你确认我们的会议议程。"),
            ("再见", "Goodbye."),
            ("Thanks", "谢谢！"),
            ("你好", "！！！"),
            ("现在几点", "很抱歉，我无法获知您当前所在时区的时间。")
        ] {
            XCTAssertFalse(check(source, draft).passed, source)
        }
        XCTAssertTrue(check("整理结果：小组完成复核", "整理结果：小组完成复核。").passed)
        XCTAssertTrue(check("好的", "好的。").passed)
        XCTAssertTrue(check("OK", "OK!").passed)
    }
}
