import Foundation

/// Waiting for work with an upper bound.
public enum Deadline {
    /// Wait for a task's result, or give up after `timeout` (the task keeps running).
    ///
    /// Unlike a task group, this returns at the deadline even when the work
    /// cannot be cancelled (a blocking bridge call).
    ///
    /// - Parameters:
    ///   - task: The work.
    ///   - timeout: The longest wait.
    /// - Returns: `true` if the task finished in time.
    public static func wait(for task: Task<Void, Never>, timeout: Duration) async -> Bool {
        let once: Once = Once()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            Task {
                await task.value
                if once.claim() {
                    continuation.resume(returning: true)
                }
            }
            Task {
                try? await Task.sleep(for: timeout)
                if once.claim() {
                    continuation.resume(returning: false)
                }
            }
        }
    }

    /// A flag that can be claimed once, from any thread.
    final class Once: @unchecked Sendable {
        /// Guards `claimed`.
        private let lock: NSLock = NSLock()
        /// Whether it was claimed.
        private var claimed: Bool = false

        /// Claim the flag.
        ///
        /// - Returns: `true` for the first caller only.
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !claimed else {
                return false
            }
            claimed = true
            return true
        }
    }
}
