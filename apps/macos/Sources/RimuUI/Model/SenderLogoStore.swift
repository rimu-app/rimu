import AppKit
import Observation
import RimuCore

/// Company logos for sender avatars, kept in memory for the run so scrolling
/// stays smooth. A domain is asked for once: first the core's cache (fast,
/// no network), then, when that answer is missing or stale, a network lookup
/// off the main thread, at most `maxConcurrentLookups` at a time. Avatars show
/// initials until a logo arrives. Nothing is looked up or shown while company
/// logos are off, or for a message whose sender the account's provider does not
/// vouch for: a forged sender must not get the real company's logo.
@MainActor
@Observable
public final class SenderLogoStore {
    /// What is known about a domain this run.
    enum Entry: Equatable {
        /// Being read or looked up.
        case loading
        /// A logo to draw.
        case logo(NSImage)
        /// No logo: draw initials.
        case none
    }

    /// A message as an avatar's proof of its sender. The mailbox is part of
    /// it, because a message moved to Junk is no longer vouched for.
    struct Proof: Hashable, Sendable {
        /// The message.
        let messageID: UInt64
        /// The mailbox it is shown from, if any.
        let mailboxID: Int64?

        /// The proof a listed or opened message gives.
        ///
        /// - Parameter row: The message's row.
        init(_ row: MessageRow) {
            messageID = row.id
            mailboxID = row.mailboxId
        }
    }

    /// Network lookups allowed at the same time.
    static let maxConcurrentLookups: Int = 4

    /// What is known, by lookup domain.
    private(set) var entries: [String: Entry] = [:]
    /// Whether each message's sender is vouched for, once asked.
    private(set) var verdicts: [Proof: Bool] = [:]
    /// Bumped by `reset()`, so avatars ask again.
    private(set) var generation: Int = 0

    /// Whether every sender counts as vouched for (pictures of the app only).
    @ObservationIgnored private var trustsEverySender: Bool = false
    /// The bridge.
    @ObservationIgnored private let service: MailService
    /// Whether a logo the cache lacks is looked up on the network.
    @ObservationIgnored private let asksNetwork: Bool
    /// Whether company logos are on (checked before every lookup and by every avatar).
    @ObservationIgnored let isEnabled: @MainActor () -> Bool
    /// Lookup domains by lower-cased address (`nil`: a person's provider).
    @ObservationIgnored private var domains: [String: String?] = [:]
    /// Lookups running now.
    @ObservationIgnored private var running: Int = 0
    /// Lookups waiting for a free slot.
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []

    /// Create the store.
    ///
    /// - Parameters:
    ///   - service: The bridge.
    ///   - asksNetwork: Whether a logo the cache lacks is looked up; not in a snapshot run.
    ///   - isEnabled: Whether company logos are on.
    public init(service: MailService, asksNetwork: Bool = true, isEnabled: @escaping @MainActor () -> Bool) {
        self.service = service
        self.asksNetwork = asksNetwork
        self.isEnabled = isEnabled
    }

    /// The domain a sender's logo is looked up under (remembered per address).
    ///
    /// - Parameter email: The sender's address.
    /// - Returns: The domain, or `nil` for a personal provider or no domain.
    func domain(forEmail email: String) -> String? {
        let key: String = email.lowercased()
        if let known = domains[key] {
            return known
        }
        let domain: String? = service.logoDomain(email: email)
        domains[key] = domain
        return domain
    }

    /// The logo to draw for a message's sender.
    ///
    /// - Parameters:
    ///   - domain: The sender's lookup domain.
    ///   - proof: The message.
    /// - Returns: The image, or `nil` while none is known or the sender is
    ///   not vouched for.
    func image(for domain: String, provenBy proof: Proof) -> NSImage? {
        verdicts[proof] == true ? image(for: domain) : nil
    }

    /// Ask whether a message's sender is vouched for (once per message and
    /// mailbox), and only then for the logo. Does nothing while company
    /// logos are off. A message that cannot be read counts as not vouched
    /// for and is asked about again the next time.
    ///
    /// - Parameters:
    ///   - domain: The sender's lookup domain.
    ///   - proof: The message.
    func load(_ domain: String, provenBy proof: Proof) async {
        guard isEnabled() else {
            return
        }
        if verdicts[proof] == nil {
            if trustsEverySender {
                verdicts[proof] = true
            } else {
                let service: MailService = service
                verdicts[proof] = try? await Background.run { try service.isSenderVerified(messageID: proof.messageID) }
            }
        }
        if verdicts[proof] == true {
            await load(domain)
        }
    }

    /// The logo known for a domain.
    ///
    /// - Parameter domain: The lookup domain.
    /// - Returns: The image, or `nil` while none is known.
    func image(for domain: String) -> NSImage? {
        if case .logo(let image)? = entries[domain] {
            return image
        }
        return nil
    }

    /// Read a domain's logo from the cache, and look it up when the cache has
    /// none or an old one. Does nothing when the domain is already known or
    /// being read, or while company logos are off.
    ///
    /// - Parameter domain: The lookup domain.
    func load(_ domain: String) async {
        guard isEnabled(), entries[domain] == nil else {
            return
        }
        entries[domain] = .loading
        let service: MailService = service
        let cached: SenderLogoState? = try? await Background.run { try service.senderLogo(domain: domain) }
        var skipBimi: Bool = false
        if let logo = cached?.logo {
            if let image = LogoDecoder.image(from: logo.bytes) {
                entries[domain] = .logo(image)
            } else {
                // An SVG NSImage cannot draw: ask for the favicon instead.
                skipBimi = Self.isBimi(logo.source)
            }
        }
        guard asksNetwork, cached?.needsFetch == true || skipBimi else {
            settle(domain)
            return
        }
        await lookUp(domain, skipBimi: skipBimi)
        settle(domain)
    }

    /// Forget every logo (the cache was changed under the store, e.g. seeded).
    ///
    /// - Parameter trustingEverySender: Whether logos show for every sender
    ///   from here on; for pictures of the app, whose sample mail no
    ///   provider has checked.
    func reset(trustingEverySender: Bool = false) {
        entries = [:]
        verdicts = [:]
        trustsEverySender = trustingEverySender
        generation += 1
    }

    /// Look a domain up on the network and keep a logo that draws; a BIMI
    /// SVG that does not draw is followed by one lookup without BIMI.
    ///
    /// - Parameters:
    ///   - domain: The lookup domain.
    ///   - skipBimi: Whether to skip BIMI from the start.
    private func lookUp(_ domain: String, skipBimi: Bool) async {
        await acquire()
        defer { release() }
        guard isEnabled() else {
            return
        }
        let service: MailService = service
        guard let found = try? await Background.run({ try service.fetchSenderLogo(domain: domain, skipBimi: skipBimi) })
        else {
            return
        }
        if let image = LogoDecoder.image(from: found.bytes) {
            entries[domain] = .logo(image)
            return
        }
        guard !skipBimi, Self.isBimi(found.source), isEnabled() else {
            return
        }
        if let fallback = try? await Background.run({ try service.fetchSenderLogo(domain: domain, skipBimi: true) }),
            let image = LogoDecoder.image(from: fallback.bytes)
        {
            entries[domain] = .logo(image)
        }
    }

    /// Mark a domain that ended without a logo as having none, or forget it
    /// when logos were turned off meanwhile: its lookup may not have run.
    ///
    /// - Parameter domain: The lookup domain.
    private func settle(_ domain: String) {
        if entries[domain] == .loading {
            entries[domain] = isEnabled() ? Entry.none : nil
        }
    }

    /// Whether a logo came from BIMI.
    ///
    /// - Parameter source: Where it came from.
    /// - Returns: `true` for BIMI.
    private static func isBimi(_ source: SenderLogoSource) -> Bool {
        switch source {
        case .bimi: return true
        case .favicon: return false
        }
    }

    /// Wait for a free lookup slot.
    private func acquire() async {
        if running < Self.maxConcurrentLookups {
            running += 1
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiting.append(continuation)
        }
    }

    /// Hand the slot to the next waiting lookup, or free it.
    private func release() {
        if waiting.isEmpty {
            running -= 1
        } else {
            waiting.removeFirst().resume()
        }
    }
}
