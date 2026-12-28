import Foundation
import RimuCore

/// What Rimu can say about a person when the pointer rests on their name.
struct ContactCard: Equatable, Sendable {
    /// A row under the name: what it is and its value.
    struct Row: Equatable, Sendable {
        /// "Last message", "Received", "Sent".
        let title: String
        /// The value; `nil` for a line that only says something.
        let value: String?
    }

    /// The name; `nil` when no mail ever gave one.
    let name: String?
    /// The address.
    let email: String
    /// The rows.
    let rows: [Row]

    /// Put a person's card together.
    ///
    /// - Parameters:
    ///   - person: The person as shown; the name wins over the one in `details`.
    ///   - details: What the mail on this Mac says about the address; `nil` for one without any.
    ///   - isOwn: Whether it is one of the user's own addresses, which nothing is counted for.
    ///   - now: The current time.
    ///   - calendar: The calendar to compare days in.
    init(person: Person, details: ContactDetails?, isOwn: Bool, now: Date = Date(), calendar: Calendar = .current) {
        self.email = person.email
        self.name = [person.name, details?.name].compactMap { $0 }
            .first { !$0.isEmpty && $0.caseInsensitiveCompare(person.email) != .orderedSame }
        guard !isOwn else {
            self.rows = []
            return
        }
        guard let details else {
            self.rows = [Row(title: "No mail yet", value: nil)]
            return
        }
        let date: String = MessageFormatting.contactDate(details.lastMessage, now: now, calendar: calendar)
        let counts: [(String, UInt32)] = [("Received", details.received), ("Sent", details.sent)]
        self.rows =
            (date.isEmpty ? [] : [Row(title: "Last message", value: date)])
            + counts.filter { $0.1 > 0 }.map { Row(title: $0.0, value: $0.1.formatted()) }
    }
}

/// Reads what the mail on this Mac says about a person. Nothing is looked
/// up anywhere else. One for the app and one for each compose window; views
/// get it from the environment.
@MainActor
final class ContactLookup {
    /// The mail core.
    private let service: MailService
    /// The user's own addresses, lower-cased.
    private let ownAddresses: @MainActor () -> Set<String>

    /// Create a lookup.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - ownAddresses: The user's own addresses, lower-cased.
    init(service: MailService, ownAddresses: @escaping @MainActor () -> Set<String>) {
        self.service = service
        self.ownAddresses = ownAddresses
    }

    /// A person's card, read off the main thread.
    ///
    /// - Parameter person: The person; one without an address has no card.
    /// - Returns: The card; `nil` when the mail could not be read.
    func card(for person: Person) async -> ContactCard? {
        guard !person.email.isEmpty else {
            return nil
        }
        let isOwn: Bool = ownAddresses().contains(person.email.lowercased())
        let service: MailService = self.service
        do {
            let details: ContactDetails? = try await Task.detached {
                isOwn ? nil : try service.contactDetails(email: person.email)
            }.value
            return ContactCard(person: person, details: details, isOwn: isOwn)
        } catch {
            return nil
        }
    }
}
