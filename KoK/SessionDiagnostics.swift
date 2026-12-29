import Foundation

/// 仅驻留内存，输入不含字符串、应用名、URL、语料、模型名或错误详情。
@MainActor
final class SessionDiagnostics {
    static let shared = SessionDiagnostics()
    enum Outcome: String {
        case completed = "完成", interrupted = "中断", failed = "失败", cancelled = "取消"
        case noTarget = "位置无法确认", permission = "权限不足", secure = "安全输入", empty = "无内容"
    }
    enum Path: String, CaseIterable {
        case translation = "翻译", dictation = "听写"
        var measurement: String { self == .translation ? "请求至首段" : "停止至插入流程结束" }
    }
    struct Sample {
        let outcome: Outcome
        let milliseconds: Int?
    }
    private var samples: [Path: [Sample]] = [:]
    static let limit = 100

    func record(_ path: Path, _ outcome: Outcome, seconds: TimeInterval?) {
        let value = seconds.flatMap { (0...86400).contains($0) ? Int(($0 * 1000).rounded()) : nil }
        var entries = samples[path, default: []]
        if entries.count >= Self.limit { entries.removeFirst() }
        entries.append(Sample(outcome: outcome, milliseconds: value))
        samples[path] = entries
    }

    func recordVoice(_ outcome: VoiceDictationOutcome, seconds: TimeInterval) {
        let result: Outcome = switch outcome {
        case .inserted: .completed
        case .fallbackNoTarget: .noTarget
        case .fallbackAccessibility: .permission
        case .fallbackSecureInput: .secure
        case .emptyTranscript: .empty
        case .failed: .failed
        }
        record(.dictation, result, seconds: seconds)
    }

    func clear() { samples.removeAll() }

    func append(to report: inout DiagnosticsReport) {
        for path in Path.allCases {
            guard let entries = samples[path], let last = entries.last else { continue }
            let values = entries.filter { $0.outcome == .completed }.compactMap(\.milliseconds).sorted()
            report.add("本次启动·\(path.rawValue)（最近 \(entries.count) 次）", "最近一次\(last.outcome.rawValue)，有效耗时 \(values.count) 次")
            guard !values.isEmpty else { continue }
            func percentile(_ percent: Int) -> Int { values[(values.count * percent + 99) / 100 - 1] }
            let note = values.count < 30 ? "（不足 30 次，仅供参考）" : ""
            report.add(path.measurement, "P50 \(percentile(50)) ms，P95 \(percentile(95)) ms\(note)")
        }
    }
}
