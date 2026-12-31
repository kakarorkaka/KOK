//
//  UsageMetrics.swift
//  KoK
//
//  使用数据：只记「做了什么动作、花了多久、发生在哪一类 App 里」。
//
//  三条硬约束：
//  1. **字段全是枚举或数字**——没有一个自由文本字段。所以即使这个文件被误传出去，
//     也带不出任何用户内容（正文、图片、音频、文件名、App 名字都不会在里面）。
//  2. **只写本机，不上传。** 首版只看漏斗（激活、首次成功、留存），不做画像。
//     将来若要上传，必须另加一次明确授权，并在这里写清楚。
//  3. **明示 + 可关。** 设置里一键关闭并清空；关掉之后一条都不写。
//
//  为什么要有它：没有这三个数（激活率、首次成功时间、留存），团队只能凭感觉决定
//  下一步做什么——而「闭环」这件事成立与否，恰恰只能靠数据判断。
//

import Foundation
import AppKit

// MARK: - 事件

/// 记录的动作。刻意只用枚举：新增动作必须在这里显式加一个 case，
/// 这样「记录了什么」永远是一份可以逐条审阅的清单。
enum UsageEventKind: String, Codable, CaseIterable {
    case appLaunched
    case onboardingCompleted
    case permissionAccessibilityGranted
    case permissionMicrophoneGranted
    case permissionScreenRecordingGranted

    /// 抓到了选区并翻译完成
    case translateCompleted
    case translateFailed
    /// 翻译卡片写回原处成功
    case translateReplaced

    case askCompleted
    case askFailed
    /// 问答回答插回来源 App 成功
    case answerApplied

    case dictationInserted
    case dictationFallback

    case screenshotCaptured
    case ocrTranslated
    /// 按了快捷键但没抓到选区
    case captureFailed

    /// 算不算「把结果送进了用户的文档」——北极星指标只数这些。
    var isAppliedResult: Bool {
        switch self {
        case .translateReplaced, .answerApplied, .dictationInserted:
            return true
        default:
            return false
        }
    }

    /// 属于哪一种输入方式（用来判断「闭环」是否成立：同时用两种以上的人是不是更愿意留下）。
    var inputMode: InputMode? {
        switch self {
        case .translateCompleted, .translateFailed, .translateReplaced: return .translate
        case .askCompleted, .askFailed, .answerApplied: return .ask
        case .dictationInserted, .dictationFallback: return .dictation
        case .ocrTranslated: return .screen
        default: return nil
        }
    }

    enum InputMode: String, CaseIterable {
        case translate, ask, dictation, screen
    }
}

/// 事件发生在哪一类 App 里。
///
/// **只留类别，不留 App 名字和 bundle id**：知道「在邮件里」对判断场景有用，
/// 知道「在某某邮箱客户端里」就接近于识别用户了。
enum UsageAppCategory: String, Codable, CaseIterable {
    case mail, chat, code, browser, document, notes, design, other, unknown

    static func from(bundleIdentifier: String?) -> UsageAppCategory {
        guard let raw = bundleIdentifier?.lowercased(), !raw.isEmpty else { return .unknown }

        // 先按完整 bundle id 精确匹配，再退到关键字。
        // 关键字命中是「够用就好」的粗分类：分错一个类别不影响任何结论。
        let exact: [String: UsageAppCategory] = [
            "com.apple.mail": .mail,
            "com.microsoft.outlook": .mail,
            "com.tencent.foxmail": .mail,
            "com.tencent.xinwechat": .chat,
            "com.apple.messages": .chat,
            "com.tinyspeck.slackmacgap": .chat,
            "com.apple.dt.xcode": .code,
            "com.microsoft.vscode": .code,
            "com.googlecode.iterm2": .code,
            "com.apple.terminal": .code,
            "dev.warp.warp": .code,
            "com.google.chrome": .browser,
            "org.mozilla.firefox": .browser,
            "com.apple.safari": .browser,
            "com.microsoft.edgemac": .browser,
            "com.apple.notes": .notes,
            "com.apple.reminders": .notes,
            "md.obsidian": .notes,
            "com.apple.pages": .document,
            "com.apple.numbers": .document,
            "com.apple.keynote": .document,
            "com.microsoft.word": .document,
            "com.microsoft.excel": .document,
            "com.microsoft.powerpoint": .document,
            "com.figma.desktop": .design
        ]
        if let match = exact[raw] { return match }

        let keywords: [(String, UsageAppCategory)] = [
            ("mail", .mail), ("outlook", .mail), ("foxmail", .mail),
            ("wechat", .chat), ("slack", .chat), ("lark", .chat), ("feishu", .chat),
            ("dingtalk", .chat), ("messages", .chat), ("telegram", .chat),
            ("xcode", .code), ("vscode", .code), ("jetbrains", .code), ("cursor", .code),
            ("iterm", .code), ("terminal", .code), ("warp", .code),
            ("chrome", .browser), ("firefox", .browser), ("safari", .browser),
            ("edge", .browser), ("arc", .browser), ("brave", .browser),
            ("word", .document), ("excel", .document), ("powerpoint", .document),
            ("pages", .document), ("keynote", .document), ("numbers", .document), ("wps", .document),
            ("notes", .notes), ("obsidian", .notes), ("notion", .notes), ("bear", .notes),
            ("figma", .design), ("sketch", .design), ("photoshop", .design)
        ]
        for (keyword, category) in keywords where raw.contains(keyword) {
            return category
        }
        return .other
    }
}

/// 一条使用事件。字段全是枚举 / 数字 / 时间，没有自由文本。
struct UsageEvent: Codable, Identifiable, Equatable {
    let id: UUID
    let kind: UsageEventKind
    let date: Date
    /// 只有「有耗时」的动作才填（翻译 / 提问 / 听写），单位毫秒
    let durationMs: Int?
    let appCategory: UsageAppCategory
    let appVersion: String
}

// MARK: - 汇总

/// 漏斗与习惯的汇总。首版只回答：激活了吗、多久第一次成功、留下来了吗。
struct UsageSummary: Equatable {
    let windowDays: Int
    /// 记录里的第一次启动时间（不受窗口限制）
    let firstLaunch: Date?
    /// 第一次把结果成功送进用户文档的时间
    let firstSuccess: Date?
    /// 窗口内有多少天用过
    let activeDays: Int
    /// 窗口内成功写回 / 插入的次数（北极星）
    let appliedResults: Int
    let counts: [UsageEventKind: Int]
    /// 窗口内用过几种输入方式
    let inputModes: Set<UsageEventKind.InputMode>
    /// 自首次启动起，第几周有活动（0 = 第一周）
    let activeWeeks: Set<Int>

    /// 从第一次启动到第一次成功用了多久；还没成功过就是 nil
    var timeToFirstSuccess: TimeInterval? {
        guard let firstLaunch, let firstSuccess else { return nil }
        return max(0, firstSuccess.timeIntervalSince(firstLaunch))
    }

    var usedMultipleInputModes: Bool { inputModes.count >= 2 }

    func count(of kind: UsageEventKind) -> Int { counts[kind] ?? 0 }

    /// 某类动作的成功率；没有样本时返回 nil（不要用 0 冒充「全部失败」）
    func successRate(success: UsageEventKind, failure: UsageEventKind) -> Double? {
        let ok = count(of: success)
        let total = ok + count(of: failure)
        guard total > 0 else { return nil }
        return Double(ok) / Double(total)
    }
}

// MARK: - 存储

@MainActor
struct UsageMetricsStore {
    // 刻意用 struct：值类型没有 deinit，避开 Swift 6.3 isolated deinit 的释放崩溃
    // （SafeFileStore 的注释里记着同一个坑）。这个类型本来也不需要身份。
    static let shared = UsageMetricsStore()

    /// 开关存 UserDefaults；关掉之后一条都不写。
    static let enabledKey = "usage_metrics_enabled"
    /// 保留天数：漏斗只看近期习惯，没必要永久留着一份行为流水。
    static let retentionDays = 90

    private let fileURL: URL
    private let defaults: UserDefaults
    private let appVersion: String
    private let enabledOverride: Bool?

    init(
        fileURL: URL? = nil,
        defaults: UserDefaults = .standard,
        appVersion: String = UsageMetricsStore.currentAppVersion,
        enabledOverride: Bool? = nil
    ) {
        self.fileURL = fileURL ?? Self.defaultFileURL
        self.defaults = defaults
        self.appVersion = appVersion
        self.enabledOverride = enabledOverride
    }

    /// 单元测试进程不该往用户真实的使用数据里写东西。
    private static let isRunningTests: Bool = {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }()

    private static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent(KoKStorage.folder, isDirectory: true)
            .appendingPathComponent("usage-events.jsonl")
    }

    nonisolated static var currentAppVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "unknown"
    }

    // MARK: - 开关

    var isEnabled: Bool {
        if let enabledOverride { return enabledOverride }
        // 测试进程默认不记录：否则每跑一次测试就往用户的真实数据里添几条假事件。
        guard !Self.isRunningTests else { return false }
        // 第一次读取时默认开启：这是纯本机记录，且在设置与引导里都明示了。
        // 真要默认关闭，就永远拿不到激活数据；用户随时可以关。
        return defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.enabledKey)
    }

    // MARK: - 记录

    /// 记一条。关闭时什么都不做，也不写文件。
    @discardableResult
    func record(
        _ kind: UsageEventKind,
        duration: TimeInterval? = nil,
        app: NSRunningApplication? = nil
    ) -> UsageEvent? {
        guard isEnabled else { return nil }

        let event = UsageEvent(
            id: UUID(),
            kind: kind,
            date: Date(),
            durationMs: duration.map { Int(max(0, $0) * 1000) },
            appCategory: UsageAppCategory.from(bundleIdentifier: app?.bundleIdentifier),
            appVersion: appVersion
        )
        append(event)
        return event
    }

    /// 权限状态变化时调用：每项权限只记一次「已授权」。
    func notePermissionStates(
        accessibility: Bool,
        microphone: Bool,
        screenRecording: Bool
    ) {
        guard isEnabled else { return }
        noteOnce(.permissionAccessibilityGranted, granted: accessibility)
        noteOnce(.permissionMicrophoneGranted, granted: microphone)
        noteOnce(.permissionScreenRecordingGranted, granted: screenRecording)
    }

    private func noteOnce(_ kind: UsageEventKind, granted: Bool) {
        guard granted else { return }
        let key = "usage_metrics_seen_\(kind.rawValue)"
        guard !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)
        record(kind)
    }

    private func append(_ event: UsageEvent) {
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var data = try? encoder.encode(event) else { return }
        data.append(0x0A)

        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    // MARK: - 读

    func loadEvents() -> [UsageEvent] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var events: [UsageEvent] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard let data = String(line).data(using: .utf8),
                  let event = try? decoder.decode(UsageEvent.self, from: data) else {
                // 坏行直接跳过：一条记不下来的事件不值得让整个功能失效
                continue
            }
            events.append(event)
        }
        return events.sorted { $0.date < $1.date }
    }

    func summary(days: Int = 30, now: Date = Date()) -> UsageSummary {
        Self.summarize(loadEvents(), windowDays: days, now: now)
    }

    static func summarize(
        _ events: [UsageEvent],
        windowDays: Int,
        now: Date = Date()
    ) -> UsageSummary {
        let sorted = events.sorted { $0.date < $1.date }
        let firstLaunch = sorted.first { $0.kind == .appLaunched }?.date ?? sorted.first?.date
        let firstSuccess = sorted.first { $0.kind.isAppliedResult }?.date

        let cutoff = now.addingTimeInterval(-Double(max(0, windowDays)) * 24 * 60 * 60)
        let recent = sorted.filter { $0.date >= cutoff }

        var counts: [UsageEventKind: Int] = [:]
        var inputModes: Set<UsageEventKind.InputMode> = []
        var dayKeys: Set<Int> = []
        var applied = 0
        for event in recent {
            counts[event.kind, default: 0] += 1
            if let mode = event.kind.inputMode { inputModes.insert(mode) }
            if event.kind.isAppliedResult { applied += 1 }
            dayKeys.insert(Int(event.date.timeIntervalSince1970 / 86_400))
        }

        var activeWeeks: Set<Int> = []
        if let firstLaunch {
            for event in sorted {
                let week = Int(event.date.timeIntervalSince(firstLaunch) / (7 * 24 * 60 * 60))
                if week >= 0 { activeWeeks.insert(week) }
            }
        }

        return UsageSummary(
            windowDays: windowDays,
            firstLaunch: firstLaunch,
            firstSuccess: firstSuccess,
            activeDays: dayKeys.count,
            appliedResults: applied,
            counts: counts,
            inputModes: inputModes,
            activeWeeks: activeWeeks
        )
    }

    // MARK: - 清理与导出

    /// 清空全部记录（设置里的「清除」）。开关状态不动。
    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        for kind in UsageEventKind.allCases {
            defaults.removeObject(forKey: "usage_metrics_seen_\(kind.rawValue)")
        }
    }

    /// 删除保留期之外的事件。启动时调用一次即可。
    func prune(now: Date = Date()) {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let cutoff = now.addingTimeInterval(-Double(Self.retentionDays) * 24 * 60 * 60)
        let kept = loadEvents().filter { $0.date >= cutoff }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = kept.compactMap { try? encoder.encode($0) }.reduce(into: Data()) { partial, line in
            partial.append(line)
            partial.append(0x0A)
        }
        try? SafeFileStore(url: fileURL).write(data)
    }

    /// 导出成 JSONL（每行一个事件），方便自己用脚本看。
    func exportJSONL() -> String {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return "" }
        return text
    }
}
