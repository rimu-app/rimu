import ShideCore

/// A link of the remote content note.
public enum RemoteContentAction: CaseIterable, Equatable, Sendable {
    /// Render this message once with remote content.
    case loadOnce
    /// Always load remote content from the sender.
    case alwaysForSender
    /// Render this message blocked again.
    case blockAgain
    /// Stop always loading remote content from the sender.
    case stop

    /// The link's label.
    public var title: String {
        switch self {
        case .loadOnce: return "Load once"
        case .alwaysForSender: return "Always for this sender"
        case .blockAgain: return "Block again"
        case .stop: return "Stop"
        }
    }
}

/// What the Figma "Remote content note" (78:196) says for a rendered message:
/// whether it shows, its icon, its summary and its links.
///
/// - Blocked: shield, "Remote content blocked · 14 images, 3 trackers",
///   "Load once" and "Always for this sender" (no links when only trackers were found).
/// - Loaded once: shield, "Loaded for this message · 3 trackers blocked",
///   "Always for this sender" and "Block again".
/// - Always: a success check, "Always loaded for <sender> · 3 trackers blocked", "Stop".
///
/// "Always for this sender" needs a known sender. Counts take the singular
/// at one; a count of zero leaves its part out.
///
/// With vendor names (Figma 201:24071) the tracker count moves out of the
/// summary, which then ends in " ·", into an accent link that opens the
/// trackers popover: "3 trackers: Mailchimp, HubSpot +1" while blocked,
/// "3 trackers blocked: …" once loaded. The count covers every tracker; at
/// most two names show, then "+N" for the other vendors. Without names the
/// link is the count alone ("1 tracker"), and the popover lists the hosts.
public struct RemoteContentNote: Equatable, Sendable {
    /// The loading state.
    public let remote: RemoteLoading
    /// Whether loadable remote content exists (trackers do not count).
    public let hasRemoteContent: Bool
    /// Remote images in the message.
    public let remoteImages: UInt32
    /// Trackers the core stripped.
    public let trackers: UInt32
    /// The sender's lower-cased address, empty when unknown.
    public let sender: String
    /// Vendors of the known trackers, distinct, in order of first appearance.
    public let trackerNames: [String]
    /// Each distinct (vendor, host) among the removed trackers, for the popover.
    public let blockedTrackers: [BlockedTracker]

    /// How many vendor names the link shows before "+N".
    static let shownNames: Int = 2

    /// Create a note from its parts.
    ///
    /// - Parameters:
    ///   - remote: The loading state.
    ///   - hasRemoteContent: Whether loadable remote content exists.
    ///   - remoteImages: Remote images.
    ///   - trackers: Trackers stripped.
    ///   - sender: The sender's address.
    ///   - trackerNames: The distinct vendors, in order of first appearance.
    ///   - blockedTrackers: The distinct (vendor, host) pairs removed.
    public init(
        remote: RemoteLoading, hasRemoteContent: Bool, remoteImages: UInt32, trackers: UInt32, sender: String,
        trackerNames: [String] = [], blockedTrackers: [BlockedTracker] = []
    ) {
        self.remote = remote
        self.hasRemoteContent = hasRemoteContent
        self.remoteImages = remoteImages
        self.trackers = trackers
        self.sender = sender
        self.trackerNames = trackerNames
        self.blockedTrackers = blockedTrackers
    }

    /// Create the note of a rendered body.
    ///
    /// - Parameter body: The core's rendering.
    public init(body: RenderedBody) {
        self.init(
            remote: body.remote, hasRemoteContent: body.hasRemoteContent, remoteImages: body.remoteImages,
            trackers: body.trackers, sender: body.sender, trackerNames: body.trackerNames,
            blockedTrackers: body.blockedTrackers)
    }

    /// Whether the note shows: there is remote content, it is not blocked, or trackers were found.
    public var isShown: Bool {
        switch remote {
        case .blocked:
            return hasRemoteContent || trackers > 0
        case .loadedOnce, .alwaysForSender:
            return true
        }
    }

    /// The icon: a shield, or a check once always loaded.
    public var icon: Icon {
        switch remote {
        case .blocked, .loadedOnce:
            return .shield
        case .alwaysForSender:
            return .check
        }
    }

    /// Whether the icon takes the success colour.
    public var isSuccess: Bool {
        switch remote {
        case .blocked, .loadedOnce:
            return false
        case .alwaysForSender:
            return true
        }
    }

    /// The summary line: followed by the trackers link when there is one
    /// ("Remote content blocked · 14 images ·"), else the plain form with the
    /// tracker count ("Remote content blocked · 14 images, 3 trackers").
    public var summary: String {
        let named: Bool = trackersLink != nil
        switch remote {
        case .blocked:
            let trackerPart: String? = named ? nil : Self.count(trackers, "tracker", "trackers")
            let parts: [String] = [Self.count(remoteImages, "image", "images"), trackerPart].compactMap { $0 }
            let base: String =
                parts.isEmpty ? "Remote content blocked" : "Remote content blocked · \(parts.joined(separator: ", "))"
            return named ? base + " ·" : base
        case .loadedOnce:
            return "Loaded for this message" + (named ? " ·" : trackersBlocked)
        case .alwaysForSender:
            return "Always loaded for \(sender)" + (named ? " ·" : trackersBlocked)
        }
    }

    /// The trackers link after the summary: the count, then at most two
    /// vendor names and "+N" ("3 trackers: Mailchimp, HubSpot +1"; "3
    /// trackers blocked: …" once remote content loaded). Trackers with no
    /// known vendor give the count alone ("1 tracker"), still a link, so
    /// the popover can show their hosts. `nil` without trackers, or when
    /// nothing is known about them: the summary then carries the count.
    public var trackersLink: String? {
        guard !blockedTrackers.isEmpty || !trackerNames.isEmpty,
            let count = Self.count(trackers, "tracker", "trackers")
        else {
            return nil
        }
        let shown: String = trackerNames.prefix(Self.shownNames).joined(separator: ", ")
        let others: Int = trackerNames.count - Self.shownNames
        let names: String = others > 0 ? "\(shown) +\(others)" : shown
        // Trackers without a known vendor still get the link (the popover
        // lists their hosts); there are just no names after the count.
        let suffix: String = names.isEmpty ? "" : ": \(names)"
        switch remote {
        case .blocked:
            return count + suffix
        case .loadedOnce, .alwaysForSender:
            return "\(count) blocked" + suffix
        }
    }

    /// The links, in order.
    public var actions: [RemoteContentAction] {
        let always: [RemoteContentAction] = sender.isEmpty ? [] : [.alwaysForSender]
        switch remote {
        case .blocked:
            return hasRemoteContent ? [.loadOnce] + always : []
        case .loadedOnce:
            return always + [.blockAgain]
        case .alwaysForSender:
            return [.stop]
        }
    }

    /// " · 3 trackers blocked", or nothing without trackers.
    private var trackersBlocked: String {
        Self.count(trackers, "tracker", "trackers").map { " · \($0) blocked" } ?? ""
    }

    /// "1 image", "14 images", or `nil` for zero.
    ///
    /// - Parameters:
    ///   - value: The count.
    ///   - one: The singular noun.
    ///   - many: The plural noun.
    /// - Returns: The phrase, or `nil` when the count is zero.
    private static func count(_ value: UInt32, _ one: String, _ many: String) -> String? {
        switch value {
        case 0: return nil
        case 1: return "1 \(one)"
        default:
            // Deliberate fallback: every count above one takes the plural.
            return "\(value) \(many)"
        }
    }
}
