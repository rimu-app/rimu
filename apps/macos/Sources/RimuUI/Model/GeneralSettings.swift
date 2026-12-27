import Foundation
import Observation

/// General preferences kept in the preference store. Shown in Settings ›
/// General ("New mail from", "Undo send", "Warn about missing attachments",
/// "Reduce file size of new images",
/// "Show quoted messages", "Reply and forward in", "Show mail in Spotlight",
/// "Search by meaning").
@MainActor
@Observable
public final class GeneralSettings {
    /// The undo-send delays on offer, in seconds; 0 is "Off".
    public nonisolated static let undoSendChoices: [Int] = [0, 5, 10, 20, 30]
    /// The undo-send delay when none was chosen.
    public nonisolated static let defaultUndoSendSeconds: Int = 5

    /// The account new messages are written from in a view that spans
    /// accounts, if one was chosen (the first account otherwise, and when
    /// the chosen one is gone).
    public var newMailAccountID: Int64? {
        didSet { store.set(newMailAccountID.map { NSNumber(value: $0) }, forKey: Keys.newMailAccount) }
    }

    /// How long a sent message waits before it goes out and can be taken
    /// back, in seconds; 0 sends at once. Applies to the next send.
    public var undoSendSeconds: Int {
        didSet { store.set(undoSendSeconds, forKey: Keys.undoSendSeconds) }
    }

    /// How many levels of quoted earlier messages a mail shows when it is
    /// opened; the rest stay folded. Applies to the next message opened.
    public var shownQuotes: ShownQuotes {
        didSet { store.set(shownQuotes.rawValue, forKey: Keys.shownQuotes) }
    }

    /// Where a reply, reply all or forward is written. Applies to the next one opened.
    public var replyEditor: ReplyEditor {
        didSet { store.set(replyEditor.rawValue, forKey: Keys.replyEditor) }
    }

    /// Whether mail is listed in Spotlight. On by default.
    public var showsMailInSpotlight: Bool {
        didSet { store.set(showsMailInSpotlight, forKey: Keys.showsMailInSpotlight) }
    }

    /// Whether a draft that mentions a file it does not carry shows the
    /// missing attachment line and has its first Send held back. On by default.
    public var warnsAboutMissingAttachments: Bool {
        didSet { store.set(warnsAboutMissingAttachments, forKey: Keys.warnsAboutMissingAttachments) }
    }

    /// Whether an image newly added to a draft (attached, pasted, dropped
    /// or inserted in the text) starts with "Reduce file size" on; the
    /// choice can still be changed per image, and images already in drafts
    /// keep theirs. Off by default.
    public var reducesNewImages: Bool {
        didSet { store.set(reducesNewImages, forKey: Keys.reducesNewImages) }
    }

    /// Whether the user wants search by meaning; `nil` until they chose (in
    /// onboarding or with the switch). An install that already had the
    /// model before the choice existed is taken as "on" at its next launch.
    public var searchByMeaning: Bool? {
        didSet { store.set(searchByMeaning, forKey: Keys.searchByMeaning) }
    }

    /// Where the preferences live.
    @ObservationIgnored private let store: PreferenceStore

    /// The preference keys.
    enum Keys {
        /// The account for new messages.
        static let newMailAccount: String = "general.newMailAccount"
        /// The undo-send delay in seconds.
        static let undoSendSeconds: String = "general.undoSendSeconds"
        /// How many levels of quoted messages start shown (`ShownQuotes.rawValue`).
        static let shownQuotes: String = "general.shownQuotes"
        /// Where replies and forwards are written (`ReplyEditor.rawValue`).
        static let replyEditor: String = "general.replyEditor"
        /// Whether mail is listed in Spotlight.
        static let showsMailInSpotlight: String = "general.showsMailInSpotlight"
        /// Whether the user wants search by meaning.
        static let searchByMeaning: String = "general.searchByMeaning"
        /// Whether the missing attachment warning is on.
        static let warnsAboutMissingAttachments: String = "general.warnsAboutMissingAttachments"
        /// Whether new images start with "Reduce file size" on.
        static let reducesNewImages: String = "general.reducesNewImages"
    }

    /// Read the preferences (no chosen account, 5 seconds of undo send,
    /// no quoted messages shown, replies in the quick reply, the missing attachment warning on,
    /// new images not reduced,
    /// mail in Spotlight and no choice about search by meaning when unset; a
    /// stored delay or reply editor that is not on offer counts as unset).
    ///
    /// - Parameter store: Where they live.
    public init(store: PreferenceStore) {
        self.store = store
        self.newMailAccountID = (store.object(forKey: Keys.newMailAccount) as? NSNumber)?.int64Value
        let seconds: Int? = (store.object(forKey: Keys.undoSendSeconds) as? NSNumber)?.intValue
        self.undoSendSeconds = seconds.flatMap { Self.undoSendChoices.contains($0) ? $0 : nil } ?? Self.defaultUndoSendSeconds
        self.shownQuotes =
            (store.object(forKey: Keys.shownQuotes) as? NSNumber).flatMap { ShownQuotes(rawValue: $0.intValue) } ?? .none
        self.replyEditor =
            (store.object(forKey: Keys.replyEditor) as? String).flatMap(ReplyEditor.init(rawValue:)) ?? .quickReply
        self.showsMailInSpotlight = store.object(forKey: Keys.showsMailInSpotlight) as? Bool ?? true
        self.searchByMeaning = store.object(forKey: Keys.searchByMeaning) as? Bool
        self.warnsAboutMissingAttachments = store.object(forKey: Keys.warnsAboutMissingAttachments) as? Bool ?? true
        self.reducesNewImages = store.object(forKey: Keys.reducesNewImages) as? Bool ?? false
    }

    /// The label of an undo-send delay: "Off", "5 seconds".
    ///
    /// - Parameter seconds: The delay.
    /// - Returns: The label.
    public nonisolated static func undoSendTitle(_ seconds: Int) -> String {
        seconds == 0 ? "Off" : "\(seconds) seconds"
    }
}
