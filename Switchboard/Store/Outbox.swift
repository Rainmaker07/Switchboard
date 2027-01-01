import Foundation

/// Sends commands one at a time. While one is on its way, newer commands for the same thing are merged,
/// so a slow or missing device gets only the latest wish instead of a backlog of old ones.
@MainActor
final class Outbox<Payload> {
    private var waiting: [(key: String, payload: Payload)] = []
    private var runner: Task<Void, Never>?
    private let merge: (Payload, Payload) -> Payload
    private let deliver: @MainActor (String, Payload) async throws -> Void
    private let finished: @MainActor (Error?) -> Void

    /// `finished` is called after each delivery that fails, and after successful ones as long as none has
    /// failed. If the network is the problem, everything still waiting is dropped; one device saying no
    /// doesn't stop the others.
    init(merge: @escaping (Payload, Payload) -> Payload = { _, new in new },
         deliver: @escaping @MainActor (String, Payload) async throws -> Void,
         finished: @escaping @MainActor (Error?) -> Void) {
        self.merge = merge
        self.deliver = deliver
        self.finished = finished
    }

    func send(_ key: String, _ payload: Payload) {
        var payload = payload
        if let i = waiting.firstIndex(where: { $0.key == key }) { payload = merge(waiting.remove(at: i).payload, payload) }
        waiting.append((key, payload))
        guard runner == nil else { return }
        runner = Task {
            var failed = false
            while !waiting.isEmpty {
                let next = waiting.removeFirst()
                do {
                    try await deliver(next.key, next.payload)
                    if !failed { finished(nil) }
                } catch {
                    if error is URLError { waiting = [] }
                    failed = true
                    finished(error)
                }
            }
            runner = nil
        }
    }

    /// Returns once everything has been sent.
    func flush() async { await runner?.value }

    func clear() { waiting = [] }
}
