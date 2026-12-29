import Foundation

/// One timer that fires at a wall-clock time: the earliest time something
/// is due (a snoozed conversation's return, a scheduled message). Armed
/// from the store at launch, after a wake from sleep and after each
/// change, so nothing depends on a timer surviving sleep or a restart: a
/// time that passed meanwhile is simply due at the next arming.
@MainActor
public final class DueTimer {
    /// The current time (tests set it).
    private let now: @MainActor () -> Date
    /// How to wait (tests drive it by hand).
    private let sleep: @Sendable (Duration) async throws -> Void
    /// The pending wait.
    private var task: Task<Void, Never>?
    /// The time the pending wait ends at.
    public private(set) var armedFor: Date?

    /// Create a timer.
    ///
    /// - Parameters:
    ///   - now: The current time.
    ///   - sleep: How to wait; defaults to `Task.sleep(for:)` (see ``RealSleep``).
    public init(
        now: @escaping @MainActor () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = RealSleep.wait
    ) {
        self.now = now
        self.sleep = sleep
    }

    /// Wait until a time, replacing any pending wait; `nil` only drops it.
    /// A time already past fires at once.
    ///
    /// - Parameters:
    ///   - date: When something is next due, if anything is.
    ///   - onDue: Called on the main actor when the time has come.
    public func arm(at date: Date?, onDue: @escaping @MainActor () async -> Void) {
        task?.cancel()
        task = nil
        armedFor = date
        guard let date else {
            return
        }
        let wait: Duration = .milliseconds(max(0, Int64((date.timeIntervalSince(now()) * 1000).rounded(.up))))
        let sleep: @Sendable (Duration) async throws -> Void = self.sleep
        task = Task { @MainActor [weak self] in
            guard (try? await sleep(wait)) != nil, !Task.isCancelled else {
                return
            }
            self?.armedFor = nil
            await onDue()
        }
    }

    /// Drop the pending wait.
    public func cancel() {
        task?.cancel()
        task = nil
        armedFor = nil
    }
}
