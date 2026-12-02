import CoreSpotlight
import Foundation
import ShideCore
import UniformTypeIdentifiers

/// Spotlight as the system search index: one named Core Spotlight index
/// that holds a searchable item per message.
///
/// Core Spotlight keys the index by the app's bundle identifier, so entries
/// survive rebuilds and updates of the app, and only this app can read or
/// change them.
public final class SpotlightIndex: SystemSearchIndex, @unchecked Sendable {
    /// Environment variable that turns Spotlight on (`1`) for a run with
    /// `SHIDE_DATA` set, which is otherwise left out of Spotlight.
    public static let environmentKey: String = "SHIDE_SPOTLIGHT"
    /// The name of the Core Spotlight index.
    static let indexName: String = "mail"
    /// The domain of every item.
    static let domain: String = "mail"

    /// The Core Spotlight index (thread-safe by Apple's contract).
    private let index: CSSearchableIndex

    /// Open the app's index.
    public init() {
        self.index = CSSearchableIndex(name: Self.indexName)
    }

    /// The index for this process, if it should feed Spotlight.
    ///
    /// Spotlight needs a bundle identifier (so `swift run` has none), and a
    /// run on another data directory (`SHIDE_DATA`) stays out of it unless
    /// `SHIDE_SPOTLIGHT=1`, so development runs on copies of the mail never
    /// replace the real entries.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - bundleIdentifier: The app's bundle identifier.
    ///   - isAvailable: Whether the system offers indexing.
    /// - Returns: The index, or `nil` when this process leaves Spotlight alone.
    public static func makeIfWanted(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        isAvailable: () -> Bool = { CSSearchableIndex.isIndexingAvailable() }
    ) -> SpotlightIndex? {
        guard wants(environment: environment, bundleIdentifier: bundleIdentifier), isAvailable() else {
            return nil
        }
        return SpotlightIndex()
    }

    /// Whether a process with this environment and bundle feeds Spotlight.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - bundleIdentifier: The app's bundle identifier.
    /// - Returns: `true` for the packaged app on its own data directory, or with `SHIDE_SPOTLIGHT=1`.
    static func wants(environment: [String: String], bundleIdentifier: String?) -> Bool {
        guard bundleIdentifier != nil else {
            return false
        }
        let usesOtherData: Bool = !(environment[DataDirectory.environmentKey] ?? "").isEmpty
        return !usesOtherData || environment[environmentKey] == "1"
    }

    /// See `SystemSearchIndex.clientState()`.
    ///
    /// - Returns: The stored token.
    public func clientState() async throws -> String? {
        let data: Data = try await index.fetchLastClientState()
        return data.isEmpty ? nil : String(data: data, encoding: .utf8)
    }

    /// See `SystemSearchIndex.index(_:clientState:)`.
    ///
    /// - Parameters:
    ///   - messages: The messages.
    ///   - clientState: The token.
    public func index(_ messages: [SystemSearchMessage], clientState: String) async throws {
        index.beginBatch()
        try await index.indexSearchableItems(messages.map(Self.item(for:)))
        try await index.endBatch(withClientState: Data(clientState.utf8))
    }

    /// See `SystemSearchIndex.remove(messageIDs:)`.
    ///
    /// - Parameter messageIDs: The messages.
    public func remove(messageIDs: [UInt64]) async throws {
        try await index.deleteSearchableItems(withIdentifiers: messageIDs.map(SystemSearchIdentifier.make(messageID:)))
    }

    /// See `SystemSearchIndex.removeAll()`.
    public func removeAll() async throws {
        try await index.deleteAllSearchableItems()
    }

    /// The searchable item of a message. It never expires (Core Spotlight
    /// drops items after a month otherwise).
    ///
    /// - Parameter message: The message.
    /// - Returns: The item.
    static func item(for message: SystemSearchMessage) -> CSSearchableItem {
        let item: CSSearchableItem = CSSearchableItem(
            uniqueIdentifier: SystemSearchIdentifier.make(messageID: message.id),
            domainIdentifier: domain,
            attributeSet: attributes(for: message))
        item.expirationDate = .distantFuture
        return item
    }

    /// What Spotlight knows about a message: an e-mail message with its
    /// subject, people, date, account and text.
    ///
    /// - Parameter message: The message.
    /// - Returns: The attributes.
    static func attributes(for message: SystemSearchMessage) -> CSSearchableItemAttributeSet {
        let attributes: CSSearchableItemAttributeSet = CSSearchableItemAttributeSet(contentType: .emailMessage)
        attributes.title = message.subject
        attributes.subject = message.subject
        attributes.authorNames = message.from.map(displayName(of:))
        attributes.authorEmailAddresses = message.from.map(\.email)
        attributes.recipientNames = message.recipients.map(displayName(of:))
        attributes.recipientEmailAddresses = message.recipients.map(\.email)
        attributes.accountHandles = [message.account]
        if let date = message.date {
            let received: Date = Date(timeIntervalSince1970: TimeInterval(date))
            attributes.contentCreationDate = received
            attributes.contentModificationDate = received
        }
        attributes.contentDescription = message.preview
        attributes.textContent = message.text
        return attributes
    }

    /// A person's name for Spotlight: the display name, else the address.
    ///
    /// - Parameter person: The person.
    /// - Returns: The name.
    static func displayName(of person: Person) -> String {
        guard let name = person.name, !name.isEmpty else {
            return person.email
        }
        return name
    }
}
