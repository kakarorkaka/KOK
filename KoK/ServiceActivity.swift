import Combine
import Foundation

/// 仅记录模型 UUID、时间和固定分类文案。不保存请求、响应、地址、名称或密钥。
@MainActor
final class ServiceActivity: ObservableObject {
    static var shared: ServiceActivity { EngineManager.shared.activity }

    struct Record: Codable, Equatable {
        var lastSuccess: Date?
        var lastFailure: Date?
        var failureSummary: String?

        var latest: Date { max(lastSuccess ?? .distantPast, lastFailure ?? .distantPast) }
        var needsAttention: Bool { lastFailure != nil && lastFailure == latest }
    }

    private static let key = "service_activity_v1"
    private let defaults: UserDefaults
    private let currentEngine: (UUID) -> EngineConfig?
    @Published private(set) var records: [UUID: Record]

    init(defaults: UserDefaults, currentEngine: @escaping (UUID) -> EngineConfig?) {
        self.defaults = defaults
        self.currentEngine = currentEngine
        records = defaults.data(forKey: Self.key).flatMap {
            try? JSONDecoder().decode([UUID: Record].self, from: $0)
        } ?? [:]
    }

    func recordSuccess(using config: EngineConfig, at date: Date = Date()) {
        guard matches(config) else { return }
        records[config.id, default: Record()].lastSuccess = date
        save()
    }

    func recordFailure(using config: EngineConfig, error: Error, at date: Date = Date()) {
        guard !(error is CancellationError), (error as? URLError)?.code != .cancelled,
              matches(config) else { return }
        var record = records[config.id] ?? Record()
        record.lastFailure = date
        record.failureSummary = ServiceError.safeSummary(for: error)
        records[config.id] = record
        save()
    }

    func forget(_ ids: [UUID]) {
        guard ids.contains(where: { records[$0] != nil }) else { return }
        records = records.filter { !ids.contains($0.key) }
        save()
    }

    /// 不接受临时测试对象、停用的模型、变更地址或凭据前发出的在途请求。
    private func matches(_ config: EngineConfig) -> Bool {
        guard let current = currentEngine(config.id) else { return false }
        return current.apiURL == config.apiURL && current.apiKey == config.apiKey &&
            current.modelName == config.modelName && current.type == config.type
    }

    private func save() {
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: Self.key) }
    }
}
