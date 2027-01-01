//
//  ActionStore.swift
//  KoK
//
//  自定义自然语言动作的本机资料与导入导出。这里只处理内存和注入的
//  UserDefaults；全局快捷键注册、内置热键冲突和应用启动由上层负责。
//

import Combine
import Foundation

struct KoKAction: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var instruction: String
    var shortcut: ActionShortcut?
    var isEnabled: Bool
    var isPinned: Bool
    var allowsReplacement: Bool
    var localSteps: [ActionTextStep]?

    var tool: ActionTool?
    var guidance: GuidedAction?

    static func local(_ tool: ActionTool) -> Self {
        var action = KoKAction(name: tool.name, instruction: "")
        action.tool = tool
        return action
    }

    var isLocal: Bool { localSteps != nil || tool != nil }
    var recipe: String { tool?.summary ?? localSteps?.map(\.title).joined(separator: " → ") ?? instruction }

    static func local(_ steps: [ActionTextStep], name: String) -> Self {
        var action = KoKAction(name: name, instruction: "")
        action.localSteps = steps
        return action
    }

    var symbol: String {
        if isPinned { return "pin" }
        if let guidance { return guidance.icon }
        if let tool { return tool.symbol }
        if isLocal { return "square.stack.3d.up" }
        switch name {
        case "润色表达", "去 AI 味": return "pencil.line"
        case "简短一点": return "arrow.down.right.and.arrow.up.left"
        case "帮我回复": return "arrowshape.turn.up.left"
        case "解释一下": return "text.bubble"
        case "提取重点", "整理成清单", "列出行动项": return "list.bullet"
        case "读懂报错": return "chevron.left.forwardslash.chevron.right"
        case "写成英文邮件": return "envelope"
        default: return "bolt.horizontal.circle"
        }
    }

    init(
        id: UUID = UUID(),
        name: String,
        instruction: String,
        shortcut: ActionShortcut? = nil,
        isEnabled: Bool = true,
        isPinned: Bool = false,
        allowsReplacement: Bool = false
    ) {
        self.id = id
        self.name = name
        self.instruction = instruction
        self.shortcut = shortcut
        self.isEnabled = isEnabled
        self.isPinned = isPinned
        self.allowsReplacement = allowsReplacement
    }
}

@MainActor
final class ActionStore: ObservableObject {
    static let shared = ActionStore()

    /// 本机资料固定使用这一个键；版本号写在资料内部，便于以后迁移。
    static let storageKey = "kok.actions.store"

    // 无新能力的存档继续按原格式写出，旧客户端遇到新格式时明确拒绝。
    private static func version(for actions: [KoKAction]) -> Int {
        if actions.contains(where: { $0.guidance != nil }) { return 4 }
        if actions.contains(where: { $0.tool != nil }) { return 3 }
        return actions.contains(where: \.isLocal) ? 2 : 1
    }
    private static let maxNameLength = 32
    private static let maxInstructionLength = 4000
    private static let maxActions = 200
    private static let maxImportBytes = 5 * 1024 * 1024
    private static let nameLocale = Locale(identifier: "en_US_POSIX")

    static var summaryTemplate: KoKAction {
        KoKAction(
            name: "提取重点",
            instruction: "请从下面这段内容中提取最重要的信息，按要点简洁列出，不遗漏关键数字、结论和待办事项。只输出要点。"
        )
    }

    /// 模板每次访问都生成新的标识，避免不同实例、不同资料库共用标识。
    static var templates: [KoKAction] {
        [
            KoKAction(
                name: "润色表达",
                instruction: "请在不改变原意的前提下，润色下面这段内容，让表达更自然、清晰、得体。直接给出润色后的文本，不要解释。"
            ),
            KoKAction(
                name: "简短一点",
                instruction: "请把下面这段内容精简得更短，同时保留关键信息、原意和必要限定。直接给出精简后的文本，不要解释。"
            ),
            KoKAction(
                name: "帮我回复",
                instruction: "请根据下面这段内容，帮我写一条得体的回复。语气自然，回应关键问题，不编造未知信息，可直接发送。只给出回复文本。"
            ),
            KoKAction(
                name: "解释一下",
                instruction: "请用通俗、清晰的语言解释下面这段内容，保留关键术语，必要时给出一个简单例子。直接给出解释，不要重复原文。"
            ),
            summaryTemplate,
            KoKAction(
                name: "列出行动项",
                instruction: "请从下面这段内容中整理出可执行的行动项，写清谁需要做什么、何时完成（原文没有的信息不要编造）。用清单输出。"
            ),
            KoKAction(
                name: "换个说法",
                instruction: "请用另一种表达方式重写下面这段内容，保持原意、事实和语气不变，让句式更自然。只给出改写后的文本。"
            ),
            KoKAction(
                name: "检查语气",
                instruction: "请检查下面这段内容的语气是否清晰、礼貌、适合当前沟通场景；如有冒犯或含混之处，请说明并给出修改后的版本。"
            ),
            KoKAction(
                name: "整理成清单",
                instruction: "请把下面这段内容整理成结构清晰的清单，按主题归类，保留原文的重要细节和顺序。直接输出清单。"
            ),
            KoKAction(
                name: "写个开头",
                instruction: "请根据下面这段内容写一个自然、简洁的开头，概括主题并引导读者继续阅读。不要加入原文没有的事实。"
            ),
            KoKAction(
                name: "去 AI 味",
                instruction: "像写给熟悉的同事一样改写。删去空洞套话、口号和不必要的总结，保留事实、数据、语气和必要的限定。不编造经历，只给正文。",
                allowsReplacement: true
            ),
            KoKAction(
                name: "检查错别字",
                instruction: "只修正明显的错别字、语法和标点问题。不要改动专有名词、数字、格式、用词习惯或语气。无误时原样返回，只输出修订文本。",
                allowsReplacement: true
            ),
            KoKAction(
                name: "读懂报错",
                instruction: "用中文说明报错发生在哪一步，区分已知信息和推测，给出最值得先检查的一处和验证方法。不要虚构代码、路径或行号。"
            ),
            KoKAction(
                name: "写成英文邮件",
                instruction: "把原文写成自然简洁的英文邮件。保留时间、专有名词和不确定语气，不自行添加承诺或落款。只输出邮件正文。"
            )
        ]
    }

    @Published private(set) var actions: [KoKAction]
    @Published private(set) var paletteShortcut: ActionShortcut?
    @Published var loadIssue: String?

    private let defaults: UserDefaults
    private var usageByAction: [UUID: UsageRecord]
    @Published private(set) var manualOrder: [UUID]?
    private var isReadOnly: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.actions = []
        self.paletteShortcut = nil
        self.loadIssue = nil
        self.usageByAction = [:]
        self.isReadOnly = false
        loadFromDefaults()
    }

    // MARK: - 修改

    func save(_ action: KoKAction) throws {
        try ensureWritable()
        try Self.validate(action)

        if let index = actions.firstIndex(where: { $0.id == action.id }) {
            for (offset, existing) in actions.enumerated() where offset != index {
                try Self.rejectNameCollision(action, with: existing)
                try Self.rejectShortcutCollision(action.shortcut, with: existing.shortcut)
            }
            if let shortcut = action.shortcut, shortcut == paletteShortcut {
                throw StoreError.shortcutConflict(shortcut.displayString)
            }

            var updated = actions
            updated[index] = action
            try persist(actions: updated, palette: paletteShortcut, usage: usageByAction)
        } else {
            guard actions.count < Self.maxActions else {
                throw StoreError.tooManyActions
            }
            for existing in actions {
                try Self.rejectNameCollision(action, with: existing)
                try Self.rejectShortcutCollision(action.shortcut, with: existing.shortcut)
            }
            if let shortcut = action.shortcut, shortcut == paletteShortcut {
                throw StoreError.shortcutConflict(shortcut.displayString)
            }

            var updated = actions
            updated.append(action)
            try persist(actions: updated, palette: paletteShortcut, usage: usageByAction)
        }
    }

    func remove(id: UUID) throws {
        try ensureWritable()
        guard let index = actions.firstIndex(where: { $0.id == id }) else {
            throw StoreError.actionNotFound
        }

        var updated = actions
        updated.remove(at: index)
        var updatedUsage = usageByAction
        updatedUsage.removeValue(forKey: id)
        try persist(actions: updated, palette: paletteShortcut, usage: updatedUsage)
    }

    func setPaletteShortcut(_ shortcut: ActionShortcut?) throws {
        try ensureWritable()
        if let shortcut {
            try Self.validateShortcut(shortcut)
            if actions.contains(where: { $0.shortcut == shortcut }) {
                throw StoreError.shortcutConflict(shortcut.displayString)
            }
        }
        if shortcut == paletteShortcut { return }
        try persist(actions: actions, palette: shortcut, usage: usageByAction)
    }

    func recordUse(id: UUID) {
        guard !isReadOnly, actions.contains(where: { $0.id == id }) else { return }
        let previousSequence = usageByAction.values.map(\.sequence).max() ?? 0
        guard previousSequence < UInt64.max else { return }

        var updated = usageByAction
        updated[id] = UsageRecord(
            actionID: id,
            lastUsedAt: Date(),
            sequence: previousSequence + 1
        )
        do {
            try persist(actions: actions, palette: paletteShortcut, usage: updated)
        } catch {
            loadIssue = "无法保存使用记录：\(error.localizedDescription)"
        }
    }

    // MARK: - 查询

    /// Manual order only affects this installation, never the shared recipe.
    /// New items sort first within their pin group until moved.
    var settingsOrder: [KoKAction] {
        let ranks = Dictionary((manualOrder ?? []).enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return actions.enumerated().sorted { left, right in
            if left.element.isPinned != right.element.isPinned { return left.element.isPinned }
            return (ranks[left.element.id] ?? -left.offset - 1) < (ranks[right.element.id] ?? -right.offset - 1)
        }.map(\.element)
    }

    @discardableResult
    func move(_ source: UUID, to target: UUID) throws -> Bool {
        try ensureWritable()
        var ordered = settingsOrder
        guard source != target,
              let from = ordered.firstIndex(where: { $0.id == source }),
              let to = ordered.firstIndex(where: { $0.id == target }),
              ordered[from].isPinned == ordered[to].isPinned else { return false }
        let moving = ordered.remove(at: from)
        ordered.insert(moving, at: to)
        try persist(actions: actions, palette: paletteShortcut, usage: usageByAction, order: ordered.map(\.id))
        return true
    }

    func restoreAutomaticOrder() throws {
        try ensureWritable()
        try persist(actions: actions, palette: paletteShortcut, usage: usageByAction, clearOrder: true)
    }

    func matching(_ query: String) -> [KoKAction] {
        if manualOrder != nil {
            return settingsOrder.filter { $0.isEnabled && PersonalSearch.matches(query: query, fields: [$0.name]) }
        }
        return actions.enumerated()
            .filter { _, action in
                action.isEnabled
                    && PersonalSearch.matches(query: query, fields: [action.name])
            }
            .sorted { lhs, rhs in
                if lhs.element.isPinned != rhs.element.isPinned {
                    return lhs.element.isPinned
                }
                let leftSequence = usageByAction[lhs.element.id]?.sequence ?? 0
                let rightSequence = usageByAction[rhs.element.id]?.sequence ?? 0
                if leftSequence != rightSequence {
                    return leftSequence > rightSequence
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    // MARK: - 导入导出

    func exportData(only id: UUID? = nil) throws -> Data {
        try ensureWritable()
        let selected = actions.filter { id == nil || id == $0.id }
        if id != nil && selected.isEmpty { throw StoreError.exportFailed }
        let export = PortableArchive(
            version: Self.version(for: selected),
            actions: selected.map { action in
                PortableAction(
                    id: action.id,
                    name: action.name,
                    instruction: action.instruction,
                    isEnabled: action.isEnabled,
                    isPinned: action.isPinned,
                    allowsReplacement: action.allowsReplacement,
                    localSteps: action.localSteps,
                    tool: action.tool,
                    guidance: action.guidance
                )
            }
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(export)
        } catch {
            throw StoreError.exportFailed
        }
    }

    /// 发现页只解码并校验分享文件，用户确认前不落库、不执行、不接管快捷键。
    func previewImport(_ data: Data) throws -> [KoKAction] {
        guard data.count <= Self.maxImportBytes else {
            throw StoreError.importTooLarge
        }

        let incoming: PortableArchive
        do {
            let decoder = JSONDecoder()
            let probe = try decoder.decode(VersionProbe.self, from: data)
            guard (1...4).contains(probe.version) else {
                throw StoreError.unsupportedVersion(probe.version)
            }
            incoming = try decoder.decode(PortableArchive.self, from: data)
        } catch let error as StoreError {
            throw error
        } catch {
            throw StoreError.invalidImport
        }

        guard incoming.actions.count <= Self.maxActions else {
            throw StoreError.importTooMany
        }


        var incomingIDs = Set<UUID>()
        let verified = try incoming.actions.map { item -> KoKAction in
            guard incomingIDs.insert(item.id).inserted else {
                throw StoreError.duplicateID
            }
            var candidate = KoKAction(
                id: item.id,
                name: item.name,
                instruction: item.instruction,
                shortcut: nil,
                isEnabled: false,
                isPinned: item.isPinned,
                allowsReplacement: item.allowsReplacement
            )
            candidate.localSteps = item.localSteps
            candidate.tool = item.tool
            candidate.guidance = item.guidance
            try Self.validate(candidate)
            return candidate
        }

        guard incoming.version == Self.version(for: verified) else { throw StoreError.invalidImport }
        var takenNames = Set(actions.map { Self.nameKey($0.name) })
        return verified.map { item in
            var copy = item
            copy.id = UUID()
            copy.name = Self.availableImportedName(item.name, taken: &takenNames)
            return copy
        }
    }

    func importData(_ data: Data) throws -> Int {
        try ensureWritable()
        let additions = try previewImport(data)
        guard !additions.isEmpty else { return 0 }
        guard actions.count + additions.count <= Self.maxActions else { throw StoreError.tooManyActions }
        try persist(
            actions: actions + additions,
            palette: paletteShortcut,
            usage: usageByAction
        )
        return additions.count
    }

    // MARK: - 校验

    static func validate(_ action: KoKAction) throws {
        guard !action.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StoreError.emptyName
        }
        guard action.name.count <= maxNameLength, action.name.utf8.count <= 512 else {
            throw StoreError.nameTooLong
        }
        if action.guidance != nil && action.isLocal { throw StoreError.invalidImport }
        if action.tool != nil {
            guard action.instruction.isEmpty, action.localSteps == nil, !action.allowsReplacement else {
                throw StoreError.invalidImport
            }
        } else if let steps = action.localSteps {
            guard (1...8).contains(steps.count), action.instruction.isEmpty else { throw StoreError.invalidImport }
        } else if action.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw StoreError.emptyInstruction
        }
        guard action.instruction.count <= maxInstructionLength, action.instruction.utf8.count <= 20_000 else {
            throw StoreError.instructionTooLong
        }
        if let shortcut = action.shortcut {
            try validateShortcut(shortcut)
        }
    }

    private static func validateShortcut(_ shortcut: ActionShortcut) throws {
        if let issue = shortcut.validationError {
            throw StoreError.invalidShortcut(issue)
        }
    }

    private static func rejectNameCollision(_ candidate: KoKAction, with existing: KoKAction) throws {
        guard candidate.id != existing.id else { return }
        if nameKey(candidate.name) == nameKey(existing.name) {
            throw StoreError.duplicateName(candidate.name)
        }
    }

    private static func rejectShortcutCollision(
        _ candidate: ActionShortcut?,
        with existing: ActionShortcut?
    ) throws {
        guard let candidate, candidate == existing else { return }
        throw StoreError.shortcutConflict(candidate.displayString)
    }

    private static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCompatibilityMapping
            .folding(
                options: [.caseInsensitive, .widthInsensitive],
                locale: nameLocale
            )
    }

    private static func availableImportedName(
        _ requested: String,
        taken: inout Set<String>
    ) -> String {
        let requestedKey = nameKey(requested)
        if taken.insert(requestedKey).inserted {
            return requested
        }

        let base = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        var number = 2
        while true {
            let suffix = "（\(number)）"
            let prefix = String(base.prefix(max(0, maxNameLength - suffix.count)))
            let candidate = prefix + suffix
            if taken.insert(nameKey(candidate)).inserted {
                return candidate
            }
            number += 1
        }
    }

    // MARK: - 本机资料

    private func loadFromDefaults() {
        guard let stored = defaults.object(forKey: Self.storageKey) else {
            // 首次启动只显示系统动作，文字模板从「发现」按需添加。
            actions = []
            paletteShortcut = nil
            usageByAction = [:]
            loadIssue = nil
            isReadOnly = false
            return
        }
        guard let data = stored as? Data else {
            markReadOnly("本机动作数据的存储类型无效。")
            return
        }

        do {
            let decoder = JSONDecoder()
            let probe = try decoder.decode(VersionProbe.self, from: data)
            guard (1...4).contains(probe.version) else {
                throw StoreError.unsupportedVersion(probe.version)
            }
            let archive = try decoder.decode(Archive.self, from: data)
            let state = try Self.validated(archive)
            actions = state.actions
            paletteShortcut = state.palette
            usageByAction = state.usage
            manualOrder = archive.manualOrder
            loadIssue = nil
            isReadOnly = false
        } catch {
            let reason = (error as? StoreError)?.localizedDescription
                ?? StoreError.corruptData.localizedDescription
            markReadOnly(reason)
        }
    }

    private static func validated(_ archive: Archive) throws
        -> (actions: [KoKAction], palette: ActionShortcut?, usage: [UUID: UsageRecord]) {
        guard archive.version == version(for: archive.actions) else {
            throw StoreError.unsupportedVersion(archive.version)
        }
        guard archive.actions.count <= maxActions else {
            throw StoreError.tooManyActions
        }

        var ids = Set<UUID>()
        var names = Set<String>()
        var shortcuts = Set<ActionShortcut>()
        for action in archive.actions {
            try validate(action)
            guard ids.insert(action.id).inserted else {
                throw StoreError.duplicateID
            }
            guard names.insert(nameKey(action.name)).inserted else {
                throw StoreError.duplicateName(action.name)
            }
            if let shortcut = action.shortcut {
                guard shortcuts.insert(shortcut).inserted else {
                    throw StoreError.shortcutConflict(shortcut.displayString)
                }
            }
        }

        var palette: ActionShortcut?
        if let shortcut = archive.paletteShortcut {
            try validateShortcut(shortcut)
            guard shortcuts.insert(shortcut).inserted else {
                throw StoreError.shortcutConflict(shortcut.displayString)
            }
            palette = shortcut
        }

        var usage: [UUID: UsageRecord] = [:]
        var sequences = Set<UInt64>()
        for record in archive.usage {
            guard ids.contains(record.actionID),
                  usage[record.actionID] == nil,
                  record.sequence > 0,
                  sequences.insert(record.sequence).inserted
            else {
                throw StoreError.corruptData
            }
            usage[record.actionID] = record
        }
        return (archive.actions, palette, usage)
    }

    private func markReadOnly(_ reason: String) {
        actions = []
        paletteShortcut = nil
        usageByAction = [:]
        isReadOnly = true
        loadIssue = "无法读取本机动作数据：\(reason) 原始数据未被覆盖，本次会话已暂停保存更改。"
    }

    private func ensureWritable() throws {
        if isReadOnly {
            throw StoreError.readOnly
        }
    }

    private func persist(
        actions newActions: [KoKAction],
        palette newPalette: ActionShortcut?,
        usage newUsage: [UUID: UsageRecord],
        order: [UUID]? = nil,
        clearOrder: Bool = false
    ) throws {
        let ids = Set(newActions.map(\.id))
        let updatedOrder = clearOrder ? nil : (order ?? manualOrder)?.filter(ids.contains)
        let data: Data
        do {
            let archive = Archive(
                version: Self.version(for: newActions),
                actions: newActions,
                paletteShortcut: newPalette,
                usage: newUsage.values.sorted { $0.sequence < $1.sequence },
                manualOrder: updatedOrder
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            data = try encoder.encode(archive)
        } catch {
            throw StoreError.storageFailed
        }

        // 保留旧值以便写入校验失败时回滚；UserDefaults 没有事务 API。
        let previous = defaults.object(forKey: Self.storageKey)
        defaults.set(data, forKey: Self.storageKey)
        guard defaults.data(forKey: Self.storageKey) == data else {
            if let previous {
                defaults.set(previous, forKey: Self.storageKey)
            } else {
                defaults.removeObject(forKey: Self.storageKey)
            }
            throw StoreError.storageFailed
        }

        actions = newActions
        paletteShortcut = newPalette
        usageByAction = newUsage
        manualOrder = updatedOrder
    }

    // MARK: - 存储与交换格式

    private struct Archive: Codable {
        let version: Int
        let actions: [KoKAction]
        let paletteShortcut: ActionShortcut?
        let usage: [UsageRecord]
        let manualOrder: [UUID]?
    }

    private struct UsageRecord: Codable {
        let actionID: UUID
        let lastUsedAt: Date
        let sequence: UInt64
    }

    private struct VersionProbe: Decodable {
        let version: Int
    }

    private struct PortableArchive: Codable {
        let version: Int
        let actions: [PortableAction]
    }

    /// 交换格式不含快捷键，也不携带本机使用记录。
    private struct PortableAction: Codable {
        let id: UUID
        let name: String
        let instruction: String
        let isEnabled: Bool
        let isPinned: Bool
        let allowsReplacement: Bool
        let localSteps: [ActionTextStep]?
        let tool: ActionTool?
        let guidance: GuidedAction?
    }

    private enum StoreError: LocalizedError {
        case readOnly
        case emptyName
        case nameTooLong
        case emptyInstruction
        case instructionTooLong
        case invalidShortcut(String)
        case duplicateName(String)
        case duplicateID
        case shortcutConflict(String)
        case actionNotFound
        case tooManyActions
        case importTooMany
        case importTooLarge
        case unsupportedVersion(Int)
        case invalidImport
        case corruptData
        case storageFailed
        case exportFailed

        var errorDescription: String? {
            switch self {
            case .readOnly:
                return "本机动作数据当前为只读，无法保存更改；原始数据未被覆盖。"
            case .emptyName:
                return "动作名称不能为空。"
            case .nameTooLong:
                return "动作名称不能超过 32 个字符。"
            case .emptyInstruction:
                return "动作指令不能为空。"
            case .instructionTooLong:
                return "动作指令不能超过 4000 个字符。"
            case .invalidShortcut(let reason):
                return "快捷键不可用：\(reason)"
            case .duplicateName(let name):
                return "已存在同名动作「\(name)」，请使用其他名称。"
            case .duplicateID:
                return "动作数据中存在重复的标识，已拒绝处理。"
            case .shortcutConflict(let display):
                return "快捷键「\(display)」已被占用，请更换组合。"
            case .actionNotFound:
                return "找不到要操作的动作。"
            case .tooManyActions:
                return "动作总数不能超过 200 条。"
            case .importTooMany:
                return "一次最多导入 200 个动作。"
            case .importTooLarge:
                return "导入数据不能超过 5 MiB。"
            case .unsupportedVersion(let version):
                return "无法读取动作版本（\(version)）。请检查文件或更新 KoK。"
            case .invalidImport:
                return "导入失败：数据格式无效或字段不完整。"
            case .corruptData:
                return "本机动作数据格式无效或内容不一致。"
            case .storageFailed:
                return "无法写入本机动作数据，本次更改未保存。"
            case .exportFailed:
                return "无法生成动作导出数据。"
            }
        }
    }
}
