import Foundation

/// A focused practice field is the sole destination for this dictation session.
/// A fresh token on refocus prevents stale results from reaching a new session.
@MainActor
final class VoicePractice {
    static let shared = VoicePractice()
    private(set) var focusedID: UUID?
    private var receive: ((String) -> Void)?

    func focus(_ id: UUID, receive: @escaping (String) -> Void) {
        focusedID = id
        self.receive = receive
    }

    func blur(_ id: UUID) {
        guard focusedID == id else { return }
        focusedID = nil
        receive = nil
    }

    func deliver(_ value: String, to id: UUID) {
        guard focusedID == id else { return }
        receive?(value)
    }
}
