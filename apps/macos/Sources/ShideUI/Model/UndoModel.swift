import Foundation
import Observation

/// An action the user can still take back.
public struct UndoOffer: Equatable, Sendable {
    /// What kind of action it was; decides how the UI restores its state.
    public enum Kind: Equatable, Sendable {
        /// The message left the mailbox (archive or trash).
        case move
        /// A flag changed (star, read state).
        case flag
    }

    /// The core's action id for `MailService.undo(actionId:)`.
    public let actionID: Int64
    /// The message the action changed.
    public let messageID: UInt64
    /// What kind of action it was.
    public let kind: Kind
    /// Short past-tense label, e.g. "Archived".
    public let label: String
}

/// Holds the current undo offer and lets it expire.
///
/// The core accepts an undo for five seconds; the offer is shown that long.
@MainActor
@Observable
public final class UndoModel {
    /// The default offer lifetime, matching the core's undo window.
    public static let defaultWindow: Duration = .seconds(5)

    /// The offer on screen, if any.
    public private(set) var offer: UndoOffer?

    /// How long an offer stays.
    @ObservationIgnored private let window: Duration
    /// Waits for the window; injected so tests need not wait.
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// The running expiry timer; exposed to tests so they can await it.
    @ObservationIgnored public private(set) var expiryTask: Task<Void, Never>?

    /// Create a model.
    ///
    /// - Parameters:
    ///   - window: How long an offer stays.
    ///   - sleep: How to wait; defaults to `Task.sleep(for:)`.
    public init(
        window: Duration = UndoModel.defaultWindow,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.window = window
        self.sleep = sleep
    }

    /// Show a new offer, replacing any earlier one, and start its timer.
    ///
    /// - Parameter offer: The offer.
    public func present(_ offer: UndoOffer) {
        expiryTask?.cancel()
        self.offer = offer
        let window: Duration = self.window
        let sleep: @Sendable (Duration) async throws -> Void = self.sleep
        expiryTask = Task { @MainActor [weak self] in
            do {
                try await sleep(window)
            } catch {
                return
            }
            guard let self, self.offer == offer else {
                return
            }
            self.offer = nil
        }
    }

    /// Remove the current offer and hand it to the caller, who undoes it.
    ///
    /// - Returns: The offer, or `nil` when none is shown.
    public func take() -> UndoOffer? {
        let current: UndoOffer? = offer
        dismiss()
        return current
    }

    /// Remove the current offer without undoing it.
    public func dismiss() {
        expiryTask?.cancel()
        expiryTask = nil
        offer = nil
    }
}
