import Foundation

/// Holds one conversation list read of `FakeMailService` after its rows
/// were taken and before they are returned, as a slow database read that
/// overlaps a change does.
final class FakeListHold: @unchecked Sendable {
    /// Guards the state below.
    private let lock: NSLock = NSLock()
    /// Whether the next read is held.
    private var armed: Bool = false
    /// Whether a read is being held now.
    private var holding: Bool = false
    /// Signalled to let the held read return.
    private let gate: DispatchSemaphore = DispatchSemaphore(value: 0)

    /// Hold the next read (once) until `release()`.
    func holdNext() {
        lock.lock()
        defer { lock.unlock() }
        armed = true
    }

    /// Whether a read is being held now.
    var isHolding: Bool {
        lock.lock()
        defer { lock.unlock() }
        return holding
    }

    /// Let the held read return.
    func release() {
        gate.signal()
    }

    /// Let the held read return, if there is one, and hold none after it.
    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        armed = false
        if holding {
            holding = false
            gate.signal()
        }
    }

    /// Called by the fake on its background thread with the rows already
    /// taken: blocks until `release()` when this read is the one to hold.
    func passThrough() {
        lock.lock()
        let hold: Bool = armed
        armed = false
        holding = holding || hold
        lock.unlock()
        guard hold else {
            return
        }
        gate.wait()
        lock.lock()
        holding = false
        lock.unlock()
    }
}
