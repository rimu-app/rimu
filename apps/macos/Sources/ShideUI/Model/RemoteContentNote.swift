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

    /// Create a note from its parts.
    ///
    /// - Parameters:
    ///   - remote: The loading state.
    ///   - hasRemoteContent: Whether loadable remote content exists.
    ///   - remoteImages: Remote images.
    ///   - trackers: Trackers stripped.
    ///   - sender: The sender's address.
    public init(remote: RemoteLoading, hasRemoteContent: Bool, remoteImages: UInt32, trackers: UInt32, sender: String) {
        self.remote = remote
        self.hasRemoteContent = hasRemoteContent
        self.remoteImages = remoteImages
        self.trackers = trackers
        self.sender = sender
    }

    /// Create the note of a rendered body.
    ///
    /// - Parameter body: The core's rendering.
    public init(body: RenderedBody) {
        self.init(
            remote: body.remote, hasRemoteContent: body.hasRemoteContent, remoteImages: body.remoteImages,
            trackers: body.trackers, sender: body.sender)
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

    /// The summary line.
    public var summary: String {
        switch remote {
        case .blocked:
            let parts: [String] = [
                Self.count(remoteImages, "image", "images"), Self.count(trackers, "tracker", "trackers"),
            ].compactMap { $0 }
            return parts.isEmpty ? "Remote content blocked" : "Remote content blocked · \(parts.joined(separator: ", "))"
        case .loadedOnce:
            return "Loaded for this message" + trackersBlocked
        case .alwaysForSender:
            return "Always loaded for \(sender)" + trackersBlocked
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
