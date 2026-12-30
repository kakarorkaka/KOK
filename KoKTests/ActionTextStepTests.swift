//
//  ActionTextStepTests.swift
//  KoKTests
//
//  本地文本整理步骤：枚举契约、每个步骤的 apply 语义（含 CRLF、空行、已有列表前缀、去重顺序），
//  以及 suggest 对纯本地中文指令的整句识别与拒绝。
//

import XCTest

private func requireSendable<T: Sendable>(_: T.Type) {}

@MainActor
final class ActionTextStepTests: XCTestCase {
    // MARK: - 枚举契约

    func testCasesRawValuesTitlesCodableAndHashable() throws {
        let expected: [(ActionTextStep, String, String)] = [
            (.trimLines, "trimLines", "去首尾空白"),
            (.removeEmptyLines, "removeEmptyLines", "去空行"),
            (.uniqueLines, "uniqueLines", "去重"),
            (.bullets, "bullets", "加项目符号"),
            (.numbered, "numbered", "加序号"),
            (.sortLines, "sortLines", "排序"),
            (.uppercase, "uppercase", "转大写"),
            (.lowercase, "lowercase", "转小写"),
        ]

        XCTAssertEqual(ActionTextStep.allCases, expected.map(\.0))
        for (step, rawValue, title) in expected {
            XCTAssertEqual(step.rawValue, rawValue)
            XCTAssertEqual(step.title, title)
        }
        XCTAssertEqual(Set(ActionTextStep.allCases).count, 8)
        XCTAssertEqual(ActionTextStep.allCases.count, 8)

        let data = try JSONEncoder().encode(ActionTextStep.allCases)
        let rawValues = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String])
        XCTAssertEqual(rawValues, expected.map(\.1))
        XCTAssertEqual(try JSONDecoder().decode([ActionTextStep].self, from: data), ActionTextStep.allCases)
        XCTAssertThrowsError(
            try JSONDecoder().decode(ActionTextStep.self, from: Data("\"numberLines\"".utf8)),
            "未知步骤不应被解码"
        )
    }

    func testTypeIsSendable() {
        requireSendable(ActionTextStep.self)
    }

    // MARK: - CRLF 与换行

    func testApplyNormalizesCRLFAndLoneCRToLF() {
        XCTAssertEqual(ActionTextStep.trimLines.apply("  a  \r\n\tb\t\r\n"), "a\nb\n")
        XCTAssertEqual(ActionTextStep.removeEmptyLines.apply("a\r\n\r\nb\r\n"), "a\nb")
        XCTAssertEqual(ActionTextStep.uniqueLines.apply("a\r\na\r\nb\r\n"), "a\nb\n")
        XCTAssertEqual(ActionTextStep.bullets.apply("a\r\nb"), "• a\n• b")
        XCTAssertEqual(ActionTextStep.numbered.apply("a\r\nb"), "1. a\n2. b")
        XCTAssertEqual(ActionTextStep.sortLines.apply("b\r\na\r\n"), "a\nb\n")
        XCTAssertEqual(ActionTextStep.uppercase.apply("a\r\nb"), "A\nB")
        XCTAssertEqual(ActionTextStep.lowercase.apply("A\r\nB"), "a\nb")
        XCTAssertEqual(ActionTextStep.bullets.apply("a\rb"), "• a\n• b")
    }

    // MARK: - trimLines

    func testTrimLinesTrimsEachLineAndKeepsBlankLines() {
        XCTAssertEqual(ActionTextStep.trimLines.apply("  第一行  \n\n\t第二行\t\n第三行"), "第一行\n\n第二行\n第三行")
        XCTAssertEqual(ActionTextStep.trimLines.apply("\u{3000}全角空格\u{3000}"), "全角空格")
        XCTAssertEqual(ActionTextStep.trimLines.apply("  "), "")
        XCTAssertEqual(ActionTextStep.trimLines.apply(""), "")
    }

    // MARK: - removeEmptyLines

    func testRemoveEmptyLinesDropsBlankAndWhitespaceOnlyLinesWithoutTrimmingOthers() {
        XCTAssertEqual(
            ActionTextStep.removeEmptyLines.apply("第一行\n\n  \n\t\n  第二行  \n第三行\n"),
            "第一行\n  第二行  \n第三行"
        )
        XCTAssertEqual(ActionTextStep.removeEmptyLines.apply(" \n\t\n"), "")
        XCTAssertEqual(ActionTextStep.removeEmptyLines.apply(""), "")
    }

    // MARK: - uniqueLines

    func testUniqueLinesKeepsFirstOccurrenceOrderAndComparesExactLineContent() {
        XCTAssertEqual(ActionTextStep.uniqueLines.apply("乙\n甲\n乙\n丙\n甲\n"), "乙\n甲\n丙\n")
        XCTAssertEqual(ActionTextStep.uniqueLines.apply("苹果\n\n苹果\n\n香蕉"), "苹果\n\n香蕉", "空行也按普通行去重")
        XCTAssertEqual(ActionTextStep.uniqueLines.apply("a\na\na"), "a")
        XCTAssertEqual(ActionTextStep.uniqueLines.apply(" a\na\n a"), " a\na", "只去掉完全相同的行，不按 trim 后内容合并")
    }

    // MARK: - bullets

    func testBulletsAddsMarkerOnlyToUnmarkedLinesAndSkipsBlankLines() {
        XCTAssertEqual(ActionTextStep.bullets.apply("甲\n乙\n丙"), "• 甲\n• 乙\n• 丙")
        XCTAssertEqual(ActionTextStep.bullets.apply("甲\n\n   \n乙"), "• 甲\n\n   \n• 乙")
        XCTAssertEqual(ActionTextStep.bullets.apply("  甲"), "• 甲")
        XCTAssertEqual(ActionTextStep.bullets.apply("•甲"), "•甲")

        let once = ActionTextStep.bullets.apply("甲\n\n乙")
        XCTAssertEqual(once, "• 甲\n\n• 乙")
        XCTAssertEqual(ActionTextStep.bullets.apply(once), once, "再次应用不得重复加前缀")
    }

    func testBulletsKeepsExistingListPrefixesWithoutDuplicatingThem() {
        let alreadyBulleted = "- 甲\n* 乙\n+ 丙\n• 丁\n· 戊\n  - 缩进"
        XCTAssertEqual(ActionTextStep.bullets.apply(alreadyBulleted), alreadyBulleted)

        // ASCII 的 - * + 只有在后面跟空白时才算列表前缀
        XCTAssertEqual(ActionTextStep.bullets.apply("-5 度\n*重点*\n+1"), "• -5 度\n• *重点*\n• +1")
    }

    // MARK: - numbered

    func testNumberedNumbersNonBlankLinesFromOneAndLeavesBlankLinesUnnumbered() {
        XCTAssertEqual(ActionTextStep.numbered.apply("甲\n乙\n丙"), "1. 甲\n2. 乙\n3. 丙")
        XCTAssertEqual(ActionTextStep.numbered.apply("甲\n\n   \n乙\n丙"), "1. 甲\n\n   \n2. 乙\n3. 丙")
        XCTAssertEqual(ActionTextStep.numbered.apply("  甲"), "1. 甲")
        XCTAssertEqual(ActionTextStep.numbered.apply(""), "")
        XCTAssertEqual(ActionTextStep.numbered.apply("\n\n"), "\n\n")
    }

    func testNumberedReplacesExistingNumberingInsteadOfStackingIt() {
        let mixed = "3) 甲\n7、乙\n（9）丙\n(4) 丁\n5. 戊\n6．己"
        XCTAssertEqual(ActionTextStep.numbered.apply(mixed), "1. 甲\n2. 乙\n3. 丙\n4. 丁\n5. 戊\n6. 己")

        let once = ActionTextStep.numbered.apply("甲\n\n乙")
        XCTAssertEqual(once, "1. 甲\n\n2. 乙")
        XCTAssertEqual(ActionTextStep.numbered.apply(once), once, "再次应用不得重复加编号")
    }

    func testNumberedDoesNotStripDecimalsOrYearLikePrefixes() {
        XCTAssertEqual(ActionTextStep.numbered.apply("1.5 元\n3.14 米"), "1. 1.5 元\n2. 3.14 米")
        XCTAssertEqual(
            ActionTextStep.numbered.apply("2024. 年度总结\n2025. 年度总结"),
            "1. 2024. 年度总结\n2. 2025. 年度总结"
        )
    }

    // MARK: - sortLines

    func testSortLinesSortsAscendingIgnoringCaseWithNaturalNumbersAndStableTies() {
        XCTAssertEqual(
            ActionTextStep.sortLines.apply("banana\nApple\napple\nBanana"),
            "Apple\napple\nbanana\nBanana",
            "忽略大小写比较，比较结果相同时保持原有先后"
        )
        XCTAssertEqual(ActionTextStep.sortLines.apply("item10\nitem2\nitem1"), "item1\nitem2\nitem10")
        XCTAssertEqual(ActionTextStep.sortLines.apply("b\n\na"), "\na\nb")
    }

    func testSortLinesKeepsTrailingNewlinesOutsideTheSort() {
        XCTAssertEqual(ActionTextStep.sortLines.apply("b\na\n"), "a\nb\n")
        XCTAssertEqual(ActionTextStep.sortLines.apply("b\na\n\n"), "a\nb\n\n")
        XCTAssertEqual(ActionTextStep.sortLines.apply(""), "")
        XCTAssertEqual(ActionTextStep.sortLines.apply("\n\n"), "\n\n")
    }

    // MARK: - uppercase / lowercase

    func testUppercaseAndLowercaseConvertWholeText() {
        XCTAssertEqual(ActionTextStep.uppercase.apply("Hello, 世界!\nStraße"), "HELLO, 世界!\nSTRASSE")
        XCTAssertEqual(ActionTextStep.lowercase.apply("Hello, 世界!\nÄÖÜ"), "hello, 世界!\näöü")
        XCTAssertEqual(ActionTextStep.uppercase.apply(""), "")
        XCTAssertEqual(ActionTextStep.lowercase.apply(""), "")
    }

    // MARK: - 步骤按顺序串联

    func testStepsComposeInGivenOrder() {
        let steps: [ActionTextStep] = [.removeEmptyLines, .uniqueLines, .numbered]
        let output = steps.reduce("苹果\n\n香蕉\n苹果\n橘子\n") { $1.apply($0) }
        XCTAssertEqual(output, "1. 苹果\n2. 香蕉\n3. 橘子")

        // 先 trim 再去重能把只差首尾空白的行合并；反过来则不会
        XCTAssertEqual([ActionTextStep.trimLines, .uniqueLines].reduce("a \na\n a") { $1.apply($0) }, "a")
        XCTAssertEqual([ActionTextStep.uniqueLines, .trimLines].reduce("a \na\n a") { $1.apply($0) }, "a\na\na")
    }

    // MARK: - suggest：能识别的纯本地指令

    func testSuggestRecognizesPureLocalInstructionsInOrder() {
        XCTAssertEqual(ActionTextStep.suggest("去空行、去重、加序号"), [.removeEmptyLines, .uniqueLines, .numbered])
        XCTAssertEqual(ActionTextStep.suggest("去掉空行，然后去重"), [.removeEmptyLines, .uniqueLines])
        XCTAssertEqual(ActionTextStep.suggest("整理成列表"), [.removeEmptyLines, .bullets])
        XCTAssertEqual(ActionTextStep.suggest("去掉空行并去重，再加序号。"), [.removeEmptyLines, .uniqueLines, .numbered])
        XCTAssertEqual(ActionTextStep.suggest("去掉空行 去重\n加序号"), [.removeEmptyLines, .uniqueLines, .numbered])
        XCTAssertEqual(ActionTextStep.suggest("加序号、去空行、去重"), [.numbered, .removeEmptyLines, .uniqueLines])
        XCTAssertEqual(ActionTextStep.suggest("去重，再去重行"), [.uniqueLines], "重复提到的步骤只保留一次")
    }

    func testSuggestRecognizesListsAndLimitedWhiteListAffixes() {
        XCTAssertEqual(ActionTextStep.suggest("整理成无序列表"), [.removeEmptyLines, .bullets])
        XCTAssertEqual(ActionTextStep.suggest("转成项目符号列表"), [.removeEmptyLines, .bullets])
        XCTAssertEqual(ActionTextStep.suggest("整理成有序列表"), [.removeEmptyLines, .numbered])
        XCTAssertEqual(ActionTextStep.suggest("转成编号列表"), [.removeEmptyLines, .numbered])
        XCTAssertEqual(ActionTextStep.suggest("加项目符号"), [.bullets])
        XCTAssertEqual(ActionTextStep.suggest("给每行加序号"), [.numbered])
        XCTAssertEqual(ActionTextStep.suggest("在每行前面添加项目符号"), [.bullets])

        XCTAssertEqual(ActionTextStep.suggest("请把下面的文字去掉空行，再去重一下，最后加上序号"),
                       [.removeEmptyLines, .uniqueLines, .numbered])
        XCTAssertEqual(ActionTextStep.suggest("去掉每行首尾空格"), [.trimLines])
        XCTAssertEqual(ActionTextStep.suggest("把字母全部转成大写"), [.uppercase])
        XCTAssertEqual(ActionTextStep.suggest("把英文全部转换成小写"), [.lowercase])
        XCTAssertEqual(ActionTextStep.suggest("全部大写"), [.uppercase])
        XCTAssertEqual(ActionTextStep.suggest("排序"), [.sortLines])
        XCTAssertEqual(ActionTextStep.suggest("按字母顺序排序"), [.sortLines])
        XCTAssertEqual(ActionTextStep.suggest("删除所有空行"), [.removeEmptyLines])
    }

    func testSuggestedStepsAppliedToTextProduceCleanResult() {
        let instruction = "去掉空行，然后去重，再加序号"
        let steps = ActionTextStep.suggest(instruction)
        XCTAssertEqual(steps, [.removeEmptyLines, .uniqueLines, .numbered])
        let source = "苹果\r\n\r\n香蕉\r\n苹果\r\n橘子\r\n"
        XCTAssertEqual(steps?.reduce(source) { $1.apply($0) }, "1. 苹果\n2. 香蕉\n3. 橘子")

        let listSteps = ActionTextStep.suggest("整理成列表")
        XCTAssertEqual(listSteps?.reduce("甲\n\n乙\n甲") { $1.apply($0) }, "• 甲\n• 乙\n• 甲",
                       "整理成列表只去空行再加项目符号，不擅自去重")
    }

    // MARK: - suggest：拒绝非纯本地指令

    func testSuggestRejectsAnythingThatIsNotEntirelyKnownLocalPhrases() {
        let rejected: [String] = [
            "", "   ", "\n", "。", "你好", "请", "把这段文字",
            "帮我写一段总结", "整理一下", "去空格", "全部加粗", "去掉所有标点", "大写的英文文章", "英文高手",
            "写一个冒泡排序", "总结这段话，然后去重", "去空行，然后帮我总结这段话", "去掉空行。然后总结一下。",
            "把这段话翻译成英文并去重", "把这段文字翻译成英文", "翻译并排序", "将下面的话润色后去重",
            "帮我把这段话润色得正式一些，再去重", "把英文翻译成中文", "去空行和翻译",
            "排序后用更正式的语气改写", "去重并保留语气", "去掉空行，再补一句结尾", "加序号然后写一首诗",
            "去掉空行，不要总结", "不要去掉空行", "去掉空行吗", "去空行或者去重", "把空行去掉",
            "删除所有空行后总结", "去空行、去重、加序号、写一句总结", "去空行、翻译", "去重、保留原顺序",
            "按照要求写一份总结", "delete empty lines", "去空行 and 去重", "trim lines",
        ]
        for instruction in rejected {
            XCTAssertNil(ActionTextStep.suggest(instruction), "不应识别为纯本地指令：\(instruction)")
        }
    }
}
