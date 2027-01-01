import RimuCore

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

/// An item at the trailing end of the remote content note.
public enum RemoteContentItem: Hashable, Sendable {
    /// A link (a ghost button).
    case link(RemoteContentAction)
    /// The (i) button ("Why"), which opens the popover that says why
    /// "Always for this sender" is not offered.
    case why

    /// The item's accessibility label.
    public var accessibilityLabel: String {
        switch self {
        case .link(let action):
            return action.title
        case .why:
            return "Why"
        }
    }
}

/// Where a message's remote content note shows.
public enum RemoteContentPlace: CaseIterable, Equatable, Sendable {
    /// Nowhere: nothing remote was found in the message.
    case hidden
    /// The full-width line between the sender row and the body.
    case banner
    /// The shield button among the sender row's buttons, with its popover.
    case senderRow
}

/// The popover of the note's (i) button: why images do not load
/// automatically for this message.
public struct RemoteContentWhy: Equatable, Sendable {
    /// The heading ("SENDER NOT VERIFIED").
    public let heading: String
    /// The explanation.
    public let text: String
}

/// What the Figma "Remote content note" (78:196) says for a rendered message:
/// where it shows, its summary and its links.
///
/// - Blocked: shield, "Remote content blocked · 14 images, 3 trackers",
///   "Load once" and "Always for this sender" (no links when only trackers were found).
/// - Loaded once: shield, "Loaded for this message · 3 trackers blocked",
///   "Always for this sender" and "Block again".
/// - Always: no line. The sender row has a shield button instead (Figma "42 ·
///   Quieter remote content note"), whose popover says "Always loaded for
///   <sender>." beside "Stop" and lists the trackers blocked.
///
/// "Always for this sender" needs a known sender whose message is verified
/// (`senderTrust`). For a sender that is not verified, or a message in Junk,
/// the (i) button stands in its place (States "Blocked unverified" and
/// "Loaded once unverified"). Encrypted mail never loads by a sender's rule
/// (`isOnlyOnRequest`), so neither stands there, as for a message without a
/// sender. Counts take the singular at one; a count of zero leaves its part out.
///
/// With vendor names (Figma 201:24071) the tracker count moves out of the
/// summary, which then ends in " ·", into an accent link that opens the
/// trackers popover: "3 trackers: Mailchimp, HubSpot +1" while blocked,
/// "3 trackers blocked: …" once loaded for the message. The count covers every tracker; at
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
    /// Whether "Always for this sender" can apply to the message, and if not, why.
    public let senderTrust: SenderTrust
    /// Whether the message loads remote content only when asked each time,
    /// never by a sender's rule (encrypted mail).
    public let isOnlyOnRequest: Bool
    /// Vendors of the known trackers, distinct, in order of first appearance.
    public let trackerNames: [String]
    /// Each distinct (vendor, host) among the removed trackers, for the popover.
    public let blockedTrackers: [BlockedTracker]

    /// How many vendor names the link shows before "+N".
    static let shownNames: Int = 2
    /// The sender row's shield button: its tooltip and accessibility label,
    /// and its popover's accessibility label.
    public static let buttonTitle: String = "Remote content"
    /// The heading of the sender row button's popover.
    public static let popoverHeading: String = "REMOTE CONTENT"

    /// Create a note from its parts.
    ///
    /// - Parameters:
    ///   - remote: The loading state.
    ///   - hasRemoteContent: Whether loadable remote content exists.
    ///   - remoteImages: Remote images.
    ///   - trackers: Trackers stripped.
    ///   - sender: The sender's address.
    ///   - senderTrust: Whether "Always for this sender" can apply; verified unless given.
    ///   - isOnlyOnRequest: Whether no sender's rule loads the message's remote content; `false` unless given.
    ///   - trackerNames: The distinct vendors, in order of first appearance.
    ///   - blockedTrackers: The distinct (vendor, host) pairs removed.
    public init(
        remote: RemoteLoading, hasRemoteContent: Bool, remoteImages: UInt32, trackers: UInt32, sender: String,
        senderTrust: SenderTrust = .verified, isOnlyOnRequest: Bool = false, trackerNames: [String] = [],
        blockedTrackers: [BlockedTracker] = []
    ) {
        self.remote = remote
        self.hasRemoteContent = hasRemoteContent
        self.remoteImages = remoteImages
        self.trackers = trackers
        self.sender = sender
        self.senderTrust = senderTrust
        self.isOnlyOnRequest = isOnlyOnRequest
        self.trackerNames = trackerNames
        self.blockedTrackers = blockedTrackers
    }

    /// Create the note of a rendered body.
    ///
    /// - Parameter body: The core's rendering.
    public init(body: RenderedBody) {
        self.init(
            remote: body.remote, hasRemoteContent: body.hasRemoteContent, remoteImages: body.remoteImages,
            trackers: body.trackers, sender: body.sender, senderTrust: body.senderTrust,
            isOnlyOnRequest: body.onlyOnRequest, trackerNames: body.trackerNames, blockedTrackers: body.blockedTrackers)
    }

    /// Where the note shows: the line while remote content is blocked (when
    /// there is any, or trackers were found) or loaded for this message
    /// only; the sender row's button once the sender is always loaded;
    /// nowhere for a blocked message with nothing remote in it.
    public var place: RemoteContentPlace {
        switch remote {
        case .blocked:
            return hasRemoteContent || trackers > 0 ? .banner : .hidden
        case .loadedOnce:
            return .banner
        case .alwaysForSender:
            return .senderRow
        }
    }

    /// The note's icon, on the line and on the sender row's button: a shield.
    public var icon: Icon {
        .shield
    }

    /// The summary: on the line, followed by the trackers link when there
    /// is one ("Remote content blocked · 14 images ·"), else the plain form
    /// with the tracker count ("Remote content blocked · 14 images, 3
    /// trackers"). For an always-loaded sender it is the popover's sentence
    /// ("Always loaded for <sender>."); the trackers follow in the popover.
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
            return "Always loaded for \(sender)."
        }
    }

    /// The popover's line where trackers were blocked and none can be
    /// listed ("3 trackers blocked"; "1 tracker blocked"): it stands in the
    /// place of the list. `nil` without trackers, or when there are rows to list.
    public var trackersBlockedCount: String? {
        guard blockedTrackers.isEmpty else {
            return nil
        }
        return Self.count(trackers, "tracker", "trackers").map { "\($0) blocked" }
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

    /// The trackers link without the vendor names ("3 trackers"; "3
    /// trackers blocked" once remote content loaded): what a note too
    /// narrow for the names shows where it shares its line with the
    /// translation note. `nil` when there is no trackers link.
    public var trackersCountLink: String? {
        guard trackersLink != nil, let count = Self.count(trackers, "tracker", "trackers") else {
            return nil
        }
        switch remote {
        case .blocked:
            return count
        case .loadedOnce, .alwaysForSender:
            return "\(count) blocked"
        }
    }

    /// The items after the flexible space, in order. "Always for this
    /// sender" (or, where it cannot apply, the (i) button) follows "Load
    /// once" while blocked and comes before "Block again" once loaded; for
    /// a message that loads only on request there is neither. For
    /// an always-loaded sender "Stop" alone, the button beside the popover's sentence.
    public var items: [RemoteContentItem] {
        let always: [RemoteContentItem]
        if isOnlyOnRequest {
            always = []
        } else {
            switch senderTrust {
            case .verified:
                always = sender.isEmpty ? [] : [.link(.alwaysForSender)]
            case .notVerified, .junk:
                always = [.why]
            case .noSender:
                always = []
            }
        }
        switch remote {
        case .blocked:
            return hasRemoteContent ? [.link(.loadOnce)] + always : []
        case .loadedOnce:
            return always + [.link(.blockAgain)]
        case .alwaysForSender:
            return [.link(.stop)]
        }
    }

    /// The links among the items, in order.
    public var actions: [RemoteContentAction] {
        items.compactMap { item in
            switch item {
            case .link(let action):
                return action
            case .why:
                return nil
            }
        }
    }

    /// What the (i) button's popover says: for a sender the provider did not
    /// confirm, or a message in Junk. `nil` when "Always for this sender"
    /// can apply, there is no sender, or the message loads only on request.
    public var why: RemoteContentWhy? {
        guard !isOnlyOnRequest else {
            return nil
        }
        switch senderTrust {
        case .notVerified:
            return RemoteContentWhy(
                heading: "SENDER NOT VERIFIED",
                text: "Your mail provider couldn’t confirm this message is from \(sender), so its images don’t load automatically.")
        case .junk:
            return RemoteContentWhy(heading: "IN JUNK", text: "Images never load automatically for messages in Junk.")
        case .verified, .noSender:
            return nil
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
