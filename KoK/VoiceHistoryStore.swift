//
//  VoiceHistoryStore.swift
//  KoK
//
//  语音输入历史：只存最终落字的文本、来源 App 和时间，不保存录音。
//  默认保留 7 天，可在「设置 ▸ 个人 ▸ 保存与清理」里修改。
//
//  这是「说话落字」的本地后悔药：插入失败、说错、想复用一段话时，
//  不必再重新说一遍。
//

import Combine
import Foundation

enum VoiceHistoryRetention: Int, CaseIterable, Identifiable {
    case never = 0
    case oneDay = 1
    case oneWeek = 7
    case oneMonth = 30
    case forever = -1

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .never: return "不保存"
        case .oneDay: return "1 天"
        case .oneWeek: return "7 天"
        case .oneMonth: return "30 天"
        case .forever: return "永久"
        }
    }
}

struct VoiceHistoryEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let text: String
    let targetApp: String
    let createdAt: Date
}

@MainActor
final class VoiceHistoryStore: ObservableObject {
    static let shared = VoiceHistoryStore()

    static let retentionKey = "voice_history_retention_days"
    static let defaultRetentionDays = 7
    static let maxEntries = 200

    @Published private(set) var entries: [VoiceHistoryEntry]

    private let fileURL: URL
    private let defaults: UserDefaults

    init(fileURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
        self.defaults = defaults
        self.entries = []
        load()
        pruneIfNeeded()
    }

    private static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent(KoKStorage.folder, isDirectory: true)
            .appendingPathComponent("voice-history.json")
    }

    var retentionDays: Int {
        defaults.object(forKey: Self.retentionKey) as? Int ?? Self.defaultRetentionDays
    }

    func add(text: String, targetApp: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, retentionDays != 0 else { return }

        let entry = VoiceHistoryEntry(
            id: UUID(),
            text: cleaned,
            targetApp: targetApp.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: Date()
        )
        entries.insert(entry, at: 0)
        if entries.count > Self.maxEntries {
            entries.removeLast(entries.count - Self.maxEntries)
        }
        pruneIfNeeded()
        save()
    }

    func remove(_ entry: VoiceHistoryEntry) {
        let before = entries.count
        entries.removeAll { $0.id == entry.id }
        if entries.count != before {
            save()
        }
    }

    /// 批量删除（个人页「删除筛选结果」用）。
    func remove(_ targets: [VoiceHistoryEntry]) {
        guard !targets.isEmpty else { return }
        let ids = Set(targets.map(\.id))
        let before = entries.count
        entries.removeAll { ids.contains($0.id) }
        if entries.count != before {
            save()
        }
    }

    /// 按关键词过滤：匹配文字或来源 App。
    func filtered(by keyword: String) -> [VoiceHistoryEntry] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }
        return entries.filter {
            $0.text.localizedCaseInsensitiveContains(trimmed)
                || $0.targetApp.localizedCaseInsensitiveContains(trimmed)
        }
    }

    /// 导出成可读的纯文本，方便备份和迁移。
    func exportText(matching query: String = "") -> String {
        Self.formatExport(PersonalSearch.history(entries, matching: query))
    }

    static func formatExport(_ selection: [VoiceHistoryEntry]) -> String {
        selection.map { entry in
            let stamp = entry.createdAt.formatted(date: .numeric, time: .shortened)
            let app = entry.targetApp.isEmpty ? "未知 App" : entry.targetApp
            return "[\(stamp)] \(app)\n\(entry.text)"
        }
        .joined(separator: "\n\n")
    }

    func clear() {
        guard !entries.isEmpty else { return }
        entries.removeAll()
        save()
    }

    /// 在启动、添加、设置变更时调用。0 = 不保存；-1 = 永久。
    func pruneIfNeeded() {
        let days = retentionDays
        if days == 0 {
            if !entries.isEmpty {
                entries.removeAll()
                save()
            }
            return
        }
        guard days > 0 else { return }

        let cutoff = Date().addingTimeInterval(-Double(days) * 24 * 60 * 60)
        let filtered = entries.filter { $0.createdAt >= cutoff }
        if filtered.count != entries.count {
            entries = filtered
            save()
        }
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let store = SafeFileStore(url: fileURL)
        let result = store.read { data in
            (try? decoder.decode([VoiceHistoryEntry].self, from: data)) != nil
        }
        guard let data = result.data,
              let decoded = try? decoder.decode([VoiceHistoryEntry].self, from: data)
        else { return }
        if result.recoveredFromBackup {
            Diagnostics.log("voice-history: 主文件损坏，已从备份恢复 \(decoded.count) 条")
        }
        entries = decoded.sorted { $0.createdAt > $1.createdAt }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        do {
            try SafeFileStore(url: fileURL).write(data)
        } catch {
            Diagnostics.log("voice-history: 保存失败 \(error.localizedDescription)")
        }
    }
}
