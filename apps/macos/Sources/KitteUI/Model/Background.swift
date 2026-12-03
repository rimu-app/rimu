import Foundation

/// Runs blocking bridge calls away from the main thread.
public enum Background {
    /// Run blocking work on a global queue and wait for it without blocking the caller's actor.
    ///
    /// - Parameters:
    ///   - qos: The priority of the queue (user-initiated unless given; long
    ///     background work passes `.utility`).
    ///   - work: The blocking work, typically one `MailService` call.
    /// - Returns: What `work` returned.
    /// - Throws: What `work` threw.
    public static func run<T: Sendable>(
        qos: DispatchQoS.QoSClass = .userInitiated, _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            DispatchQueue.global(qos: qos).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    /// Run blocking work that cannot fail on a global queue and wait for it.
    ///
    /// - Parameter work: The blocking work, typically one `MailService` call.
    /// - Returns: What `work` returned.
    public static func value<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: work())
            }
        }
    }
}
