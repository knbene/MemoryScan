import Synchronization

/// Pause und Stopp für einen laufenden Auftrag. Worker fragen zwischen zwei Bildern nach,
/// ein begonnenes Bild wird immer fertig.
public final class RunControl: Sendable {
    private struct State {
        var pauseReason: PauseReason?
        var isStopped = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    public init() {}

    public var pauseReason: PauseReason? { state.withLock(\.pauseReason) }
    public var isStopped: Bool { state.withLock(\.isStopped) }

    /// Eine vom Menschen gewählte Pause wird nicht durch einen technischen Grund ersetzt.
    public func pause(_ reason: PauseReason) {
        state.withLock { state in
            guard !state.isStopped, state.pauseReason == nil else { return }
            state.pauseReason = reason
        }
    }

    public func resume() { release { $0.pauseReason = nil } }

    public func stop() {
        release {
            $0.isStopped = true
            $0.pauseReason = nil
        }
    }

    private func release(_ change: (inout sending State) -> Void) {
        let waiting = state.withLock { state in
            change(&state)
            defer { state.waiting = [] }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }

    /// Wartet, solange pausiert ist. Gibt `false` zurück, wenn der Auftrag enden soll.
    public func checkpoint() async -> Bool {
        while true {
            let isPaused = state.withLock { !$0.isStopped && $0.pauseReason != nil }
            guard isPaused else { return !isStopped }
            await withCheckedContinuation { continuation in
                let resumeNow = state.withLock { state in
                    guard !state.isStopped, state.pauseReason != nil else { return true }
                    state.waiting.append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }
    }
}
