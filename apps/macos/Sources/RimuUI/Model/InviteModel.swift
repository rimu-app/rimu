import Foundation
import Observation

/// The invitation cards of the messages opened in the reader, as the core
/// decides them (`inviteCard`), kept per message; a message without an
/// invitation is absent and shows no card.
@MainActor
@Observable
public final class InviteModel {
    /// The cards of the messages asked about so far; a message without one is absent.
    /// Settable inside the module for development snapshots' in-memory samples.
    public internal(set) var cards: [UInt64: InviteCard] = [:]
    /// The messages whose answer is being queued now (their buttons do nothing meanwhile).
    public internal(set) var answering: Set<UInt64> = []

    /// The messages already asked about (with or without a card).
    @ObservationIgnored private var asked: Set<UInt64> = []
    /// The mail core.
    @ObservationIgnored private let service: MailService

    /// Create the model.
    ///
    /// - Parameter service: The mail core.
    public init(service: MailService) {
        self.service = service
    }

    /// A message's card.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: The card, or `nil` for a message without an invitation (or not asked about yet).
    public func card(for messageID: UInt64) -> InviteCard? {
        cards[messageID]
    }

    /// Ask the core for a message's card off the main thread, once per
    /// message unless `reload` is set (after an answer or its undo). A
    /// failure (a row that is not a stored message, such as one waiting in
    /// the Outbox) counts as no card; a failed reload keeps the card shown.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - reload: Whether to ask again for a message already asked about.
    /// - Returns: Why the card could not be read; `nil` when it was, or was not asked for.
    @discardableResult
    public func loadCard(for messageID: UInt64, reload: Bool = false) async -> Error? {
        guard reload || !asked.contains(messageID) else {
            return nil
        }
        asked.insert(messageID)
        let service: MailService = self.service
        do {
            cards[messageID] = try await Background.run { try service.inviteCard(messageID: messageID) }
            return nil
        } catch {
            if !reload {
                cards[messageID] = nil
            }
            return error
        }
    }
}
