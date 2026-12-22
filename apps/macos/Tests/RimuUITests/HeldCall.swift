import Foundation

/// Holds a call of a fake until the test lets it go (for at most ten
/// seconds, so a failing test ends).
final class HeldCall: @unchecked Sendable {
    /// Guards the state.
    private let lock: NSLock = NSLock()
    /// Whether a call waits, or waited.
    private var waiting: Bool = false
    /// Whether calls may go on.
    private var released: Bool = false

    /// Whether a call reached `wait`.
    var isWaiting: Bool {
        lock.withLock { waiting }
    }

    /// Let the call, and later ones, go on.
    func release() {
        lock.withLock { released = true }
    }

    /// Block the calling thread until `release`; not for the main thread.
    func wait() {
        lock.withLock { waiting = true }
        let end: Date = Date().addingTimeInterval(10)
        while !lock.withLock({ released }), Date() < end {
            Thread.sleep(forTimeInterval: 0.002)
        }
    }
}
