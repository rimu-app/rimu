import Foundation
import Observation

/// An action the user can still take back.
public struct UndoOffer: Equatable, Sendable {
    /// The core actions behind an offer.
    public enum Actions: Equatable, Sendable {
        /// One action on one message; undone with `undo(actionId:)`.
        case single(Int64)
        /// The actions of a whole conversation; undone together with `undoAll(actionIds:)`.
        case group([Int64])
    }

    /// What was done; decides how it is undone and how the UI restores its state.
    public enum Kind: Equatable, Sendable {
        /// Messages left the mailbox (archive or trash).
        case move(Actions, messageID: UInt64)
        /// A flag changed (star, read state).
        case flag(Actions, messageID: UInt64)
        /// A message was queued for sending; undone with `cancelSend(outboxId:)`.
        case send(outboxID: Int64, draftID: UUID)
        /// A sender's always-load rule was removed (Settings › Remote content);
        /// undone by setting it again.
        case remoteSender(address: String)
    }

    /// Distinguishes offers that look alike, so an old timer never hides a new offer.
    public let id: UUID
    /// What was done.
    public let kind: Kind
    /// Short label, e.g. "Archived" or "Sending…".
    public let label: String

    /// Create an offer.
    ///
    /// - Parameters:
    ///   - kind: What was done.
    ///   - label: The undo bar text.
    public init(kind: Kind, label: String) {
        self.id = UUID()
        self.kind = kind
        self.label = label
    }

    /// The message a move or flag changed; `nil` for a send.
    public var messageID: UInt64? {
        switch kind {
        case .move(_, let messageID), .flag(_, let messageID):
            return messageID
        case .send, .remoteSender:
            return nil
        }
    }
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

    /// Called whenever an offer is shown (another toast then gives way).
    @ObservationIgnored var onPresent: (@MainActor () -> Void)?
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
        onPresent?()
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
