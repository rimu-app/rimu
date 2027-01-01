import AppKit
import Observation
import RimuCore

/// Where a compose window stands.
public enum ComposePhase: Equatable, Sendable {
    /// Being written.
    case editing
    /// `send` is running.
    case sending
    /// Queued in the outbox; the window closes and an undo is offered.
    case sent(outboxID: Int64)
}

/// The address fields of compose.
public enum AddressField: CaseIterable, Sendable {
    /// `To`.
    case to
    /// `Cc`.
    case cc
    /// `Bcc`.
    case bcc
}

/// What a compose window does after a key.
public enum ComposeKeyOutcome: Equatable, Sendable {
    /// The key was used.
    case handled
    /// The key goes on to the focused field.
    case ignored
    /// Close the window (the close guard asks first when needed).
    case close
}

/// One finished recipient, shown as a chip.
public struct RecipientChip: Equatable, Sendable {
    /// The entry as typed.
    public let entry: String
    /// What the chip shows: the picked name, else the address.
    public let label: String
    /// Whether the entry is a valid address.
    public let isValid: Bool
}

/// A saved draft's link to the message it forwards, as last stored in the core.
public struct ForwardLink: Equatable, Sendable {
    /// The saved draft.
    public let draftID: Int64
    /// The forwarded message, or `nil` for no link.
    public let messageID: UInt64?
}

/// Which field gets the cursor when a compose window opens.
public enum ComposeFocus: Equatable, Sendable {
    /// The `To` field (new messages).
    case to
    /// The body, at its very start (replies: above the quote).
    case body
}

/// One compose window's state: the draft, validation, live preview and sending.
@MainActor
@Observable
public final class ComposeModel: Identifiable {
    /// The default delay between typing and re-rendering the preview.
    public static let defaultPreviewDebounce: Duration = .milliseconds(150)
    /// The default delay between the last edit and the autosave.
    public static let defaultAutosaveDelay: Duration = .seconds(1)

    /// Identifies the window (`WindowGroup(for: UUID.self)`).
    public let id: UUID
    /// Accounts that can send, for the From menu (development snapshots replace them with samples).
    public internal(set) var accounts: [AccountInfo]
    /// Where the cursor starts.
    public internal(set) var initialFocus: ComposeFocus
    /// How the message is answered, when the app opened this as a reply or
    /// forward; `nil` for everything else, a saved draft opened again included.
    @ObservationIgnored var answerMode: QuickReplyMode?
    /// The draft as the window opened, to tell whether anything was typed
    /// (its signature choice made, as the draft's own is).
    /// A quick reply replaces it when its mode or message changes
    /// (`QuickReplyModel.retarget`): it is then what a new box would start with.
    public internal(set) var initialDraft: ComposeDraft
    /// Whether `initialDraft` is what a new window or box for this
    /// message starts with, holding nothing of the user's. It is not for
    /// a saved draft opened again as it was saved: that start is the
    /// user's work, and a draft equal to it is unchanged, not empty.
    /// A quick reply that knows what a new box would start with says so
    /// (`startsFresh(with:)`).
    public private(set) var startsFresh: Bool

    /// The draft being written; every change schedules an autosave.
    public internal(set) var draft: ComposeDraft {
        didSet {
            guard !isRevertingDraft else {
                return
            }
            if !acceptsEdits, draft != oldValue {
                isRevertingDraft = true
                draft = oldValue
                isRevertingDraft = false
                return
            }
            // Another account or address may sign differently, or not at all.
            // Byte for byte: two spellings of an accented letter are two addresses.
            let from: [UInt8]? = draft.fromAddress.map { Array($0.utf8) }
            if draft.accountID != oldValue.accountID || from != oldValue.fromAddress.map({ Array($0.utf8) }) {
                // (The draft's own equality tells senders apart by bytes too: `ExactText`.)
                signing = nil
                refreshSigning()
            }
            // Recipients the draft gains later (a quick reply switched to
            // reply all, an address typed in the box) show their rows too;
            // a shown row stays when its last recipient is removed.
            if !draft.cc.isEmpty {
                showsCc = true
            }
            if !draft.bcc.isEmpty {
                showsBcc = true
            }
            if draft.encrypts != oldValue.encrypts {
                originalChoices += 1
            }
            if draft != oldValue {
                draftRevision += 1
                draftDidChange(from: oldValue)
            }
        }
    }
    /// Counts the changes of `draft`: one that was changed and changed
    /// back is not the same (`sendingRecord`, `quitVersion`).
    @ObservationIgnored private(set) var draftRevision: Int = 0
    /// Whether `draft` is being put back after an edit that was not taken.
    @ObservationIgnored private var isRevertingDraft: Bool = false
    /// Whether the message was handed to the core to be queued and its
    /// answer is not here yet (`handOff`, `takeBack`).
    public private(set) var isHandedOff: Bool = false
    /// What waits for that answer (`handOffEnded`).
    @ObservationIgnored private var handOffWaiters: [CheckedContinuation<Void, Never>] = []
    /// Whether the draft can be edited: not once it was handed over, since
    /// an edit would then be in neither the message nor a draft. An edit
    /// made anyway is not taken, and the editor shows the draft as it was.
    public var acceptsEdits: Bool {
        switch phase {
        case .editing:
            return true
        case .sending:
            return !isHandedOff
        case .sent:
            return false
        }
    }
    /// Whether the side-by-side preview is shown.
    public private(set) var showsPreview: Bool = false
    /// The From menu, while it is open.
    public private(set) var fromMenu: FromMenu?
    /// The last rendered preview document.
    public private(set) var previewDocument: String?
    /// The draft's quoted original rendered for the "Forwarded original"
    /// card (`renderQuoted()`), with the HTML it was rendered from; `nil`
    /// before the first render and without a quoted original.
    public internal(set) var quotedRendering: QuotedRendering?
    /// The decrypted original in the draft and the files that came with it,
    /// once known (`includeEncryptedOriginal()`).
    @ObservationIgnored var includedOriginal: IncludedOriginal?
    /// The message whose original left files in the draft that nobody could
    /// tell apart (`ComposeDraft.mayHoldOriginal`). `nil` when that is not
    /// known, as for a draft opened again, or when it can be more than one.
    @ObservationIgnored var filesLeftOf: UInt64?
    /// Whether the user was asked to check a draft that may hold parts of
    /// an encrypted original since it was opened: the next click opens the lock.
    @ObservationIgnored var wasAskedToCheck: Bool = false
    /// Counts the choices about the original: what the draft answers and how
    /// (`QuickReplyModel.retarget`), each time the lock is opened or closed,
    /// and each removal. What was asked for before one of them is not done
    /// after it, also when they cancel each other out.
    @ObservationIgnored var originalChoices: Int = 0
    /// Where the window stands.
    public internal(set) var phase: ComposePhase = .editing
    /// Why the last send failed, shown in the window.
    public internal(set) var sendError: String? {
        didSet {
            if oldValue != nil, sendError != oldValue {
                sendErrorEnded()
            }
        }
    }
    /// Called once when the send error shown now goes (the app's notice of it goes too).
    @ObservationIgnored var onSendErrorEnded: (@MainActor () -> Void)?
    /// Whether the user tried to send; from then on every entry is validated.
    public private(set) var sendAttempted: Bool = false
    /// Whether the draft was discarded (deleted); closing then saves nothing.
    public internal(set) var isDiscarded: Bool = false
    /// The saved draft's id, once saved (or when reopened from Drafts).
    public internal(set) var savedDraftID: Int64?
    /// The draft as the saved draft holds it: what was opened from
    /// Drafts, then what was last saved. A save that would write the
    /// same again is not made, so a draft opened and closed without an
    /// edit stays as it is in the core (a message taken back out of the
    /// Outbox keeps how it was to be signed, for Undo). `nil` while
    /// nothing is known to be saved.
    @ObservationIgnored var savedContent: ComposeDraft?
    /// The id under which the core keeps this draft without an account,
    /// since its account was removed (`ComposeModel+WithoutAccount.swift`).
    /// Apart from `savedDraftID`, as no account has it and no list shows it.
    @ObservationIgnored var keptID: Int64?
    /// What the core keeps under `keptID`, as far as that is known.
    @ObservationIgnored var keptContent: ComposeDraft?
    /// Whether the core ever kept this draft without an account.
    @ObservationIgnored var wasKept: Bool = false
    /// Called with `keptID` whenever the core has the draft without an account.
    @ObservationIgnored var onKept: (@MainActor (Int64) -> Void)?
    /// When the draft was last saved, for "Saved HH:mm".
    public internal(set) var lastSavedAt: Date?
    /// Why the last save failed, if it did.
    public internal(set) var saveError: String?
    /// A note about attachments (size warnings, refused files).
    public internal(set) var attachmentNotice: String? {
        didSet {
            guard let oldValue else {
                return
            }
            attachmentNoticeEnded()
            // A Send that stopped for a file that is there now, or not wanted any more.
            if attachmentNotice != oldValue, sendError == oldValue {
                sendError = nil
            }
        }
    }
    /// Called once when the note shown now goes (the app's notice of it goes too).
    @ObservationIgnored var onAttachmentNoticeEnded: (@MainActor () -> Void)?
    /// Markdown the editor should insert at the cursor and has not yet
    /// (`nextInsertion`).
    var insertions: EditorInsertions = EditorInsertions()
    /// How many files, images and templates are being read for the draft
    /// (`adding`).
    @ObservationIgnored var additionsUnderWay: Int = 0
    /// Counts how often something was begun to be added.
    @ObservationIgnored var additionsBegun: Int = 0
    /// Why files, images and templates' files could not be added, the
    /// oldest first: each stays on record whatever `attachmentNotice` says next.
    @ObservationIgnored var failureReasons: [String] = []
    /// How many of those the user went on from, by adding or removing something after them.
    @ObservationIgnored var settledFailures: Int = 0
    /// What that count was when the editor left the screen for good, until
    /// its window opens again; `nil` while it is shown.
    @ObservationIgnored var failuresWhenLeft: Int?
    /// Called with the note's text when one could not be added.
    @ObservationIgnored var onAdditionFailed: (@MainActor (String) -> Void)?
    /// How long a Send waits for those and for the editor (`additionsEnded`).
    @ObservationIgnored var additionWait: Duration = .seconds(1)
    /// Inline images whose insertion was undone in the editor, kept so that
    /// Redo can put them back (see `setInlineImages(cids:present:)`).
    @ObservationIgnored var undoneInlineImages: [ComposeAttachment] = []
    /// The width the editor should write for an inline image (from the
    /// attachment chip's size menu); each request has a new id.
    public internal(set) var imageSizeRequest: InlineImageSizeRequest?
    /// How wide each inline image is in pixels, once looked at (`nil`: not an image).
    @ObservationIgnored var inlineImagePixelWidths: [UUID: Int?] = [:]
    /// What the editor's chips show of the draft's inline images, by
    /// attachment id (`nil` for bytes that are not an image), so each file
    /// is read once.
    @ObservationIgnored var inlineImageTokens: [UUID: InlineImageToken?] = [:]
    /// What reducing each image came to, by image and limit, once measured
    /// (see `ComposeModel+ImageReduction`).
    public internal(set) var imageReductions: [ImageReductionKey: ImageReductionOutcome] = [:]
    /// Counts the changes to what "Reduce file size" shows (a choice made,
    /// a copy measured); the editor brings its image chips in line when it moves.
    public internal(set) var imageReductionRevision: Int = 0
    /// The reductions being measured off the main thread.
    @ObservationIgnored var imageReductionTasks: [ImageReductionKey: Task<ImageReductionOutcome, Never>] = [:]
    /// Whether "Reduce file size" is offered for each attachment, once looked at.
    @ObservationIgnored var imageReductionOffers: [UUID: Bool] = [:]
    /// Whether a new image starts with "Reduce file size" on (the app's
    /// preference, Settings › General › "Reduce file size of new images";
    /// off unless wired).
    @ObservationIgnored var reducesNewImages: @MainActor () -> Bool = { false }
    /// The formatting action the editor should apply to its selection (from
    /// the toolbar); each request has a new id.
    public private(set) var formatRequest: MarkdownFormatRequest?
    /// Whether Zen mode is on: only the draft text, chrome hidden.
    public private(set) var isZen: Bool = false
    /// Whether Zen has a To line: the draft had no recipient when Zen
    /// opened. It stays while the window is in Zen.
    public private(set) var showsRecipientsInZen: Bool = false
    /// Whether Zen shows the original's card, not only its line; it starts closed.
    public internal(set) var isZenOriginalOpen: Bool = false
    /// How the message will be signed when it is sent, which the mark
    /// after the From address shows; `nil` when it goes unsigned (see
    /// `ComposeModel+Signing`).
    public internal(set) var signing: OutgoingSigning?
    /// The running question to the core about `signing`; exposed so tests can await it.
    @ObservationIgnored public internal(set) var signingTask: Task<Void, Never>?
    /// Whether the Cc row is shown: from the moment the draft has Cc
    /// recipients or the row was revealed.
    public private(set) var showsCc: Bool
    /// Whether the Bcc row is shown: from the moment the draft has Bcc
    /// recipients or the row was revealed.
    public private(set) var showsBcc: Bool
    /// The people picked from suggestions who have a name (`knownName(of:)`).
    private var knownPeople: [Person] = []
    /// The recipients selected in an address field, if any (`currentSelection`).
    var recipientSelection: RecipientSelection?
    /// The recipients being dragged to another field, if any.
    var recipientDrag: RecipientDrag?
    /// Where dragged recipients can be dropped.
    @ObservationIgnored let recipientZones: RecipientZones = RecipientZones()
    /// Puts copied addresses on the clipboard; tests replace it.
    @ObservationIgnored var copyText: @MainActor (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    /// Recipient autocomplete.
    public let suggester: RecipientSuggester
    /// What is known about encrypting the message (`ComposeModel+Encryption`).
    public let encryption: ComposeEncryption = ComposeEncryption()
    /// The missing attachment warning (`ComposeModel+AttachmentWarning`).
    public let attachmentWarning: AttachmentWarning = AttachmentWarning()
    /// The templates: the menu's list and state, and the app's part of its commands.
    public let templates: ComposeTemplates = ComposeTemplates()
    /// Development snapshots only: a sample, which is never saved.
    @ObservationIgnored var isSample: Bool = false
    /// Vim mode of the text, while that is on. Tests give one with its own clipboard.
    @ObservationIgnored var vim: VimState = VimState() {
        didSet { vim.images = self }
    }

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Delay before the preview re-renders.
    @ObservationIgnored private let previewDebounce: Duration
    /// The pending preview render; exposed so tests can await it.
    @ObservationIgnored public private(set) var previewTask: Task<Void, Never>?
    /// Called on the main actor after the core queued the message.
    @ObservationIgnored var onSent: (@MainActor (ComposeModel, Int64) -> Void)?
    /// The undo-send delay in seconds, read when a message is sent (the
    /// app's preference; 0 sends at once).
    @ObservationIgnored var undoSendSeconds: @MainActor () -> Int = { GeneralSettings.defaultUndoSendSeconds }
    /// The undo-send delay the last sent message was queued with.
    @ObservationIgnored public private(set) var sentUndoSeconds: Int = GeneralSettings.defaultUndoSendSeconds
    /// The time the last send was scheduled for ("Send Later"), or `nil` for an ordinary send.
    @ObservationIgnored public private(set) var sentScheduledFor: Date?
    /// Called after the saved draft was created, updated or deleted.
    @ObservationIgnored var onDraftsChanged: (@MainActor () -> Void)?
    /// The save (or deletion) an editor makes when its box closed
    /// (`beginClose`), while it runs.
    @ObservationIgnored var closing: Task<Void, Never>?
    /// Called when that is over.
    @ObservationIgnored var onClosed: (@MainActor (ComposeModel) -> Void)?
    /// Called after the saved draft with this id was written, deleted
    /// or queued by this editor: a read of it that began before is stale.
    @ObservationIgnored var onDraftTouched: (@MainActor (Int64) -> Void)?
    /// Whether deleting the saved draft was tried and failed, so the
    /// deletion is still owed.
    public internal(set) var deletionFailed: Bool = false
    /// Whether the saved draft holds an erasure: the user emptied the
    /// reply or forward and that was saved (an autosave). It tells a
    /// reply the user emptied from one that was queued with nothing
    /// typed and came back out of the Outbox, which look the same.
    public internal(set) var savedErasure: Bool = false
    /// Whether the user emptied the draft while the save that made its
    /// saved draft was still running: without that save there would be
    /// none, so it goes (`isEmptiedInSave`).
    @ObservationIgnored var wasEmptiedInSave: Bool = false
    /// Whether the saved draft is a message that was taken back out of
    /// the Outbox (Cancel). Such a draft is the user's message even when
    /// nothing was typed in it, so it is not deleted as an untouched reply.
    public internal(set) var isCancelledMessage: Bool = false
    /// What the editor held when Trash failed to delete its saved
    /// draft: while it still holds exactly that, the discard is owed.
    var failedDiscardOf: ComposeDraft?
    /// Counts the discards begun and given up (`endDiscardAttempt`): the
    /// Retry of a failed Trash works only for the attempt that failed.
    @ObservationIgnored var discardAttempt: Int = 0
    /// Asks for the saved draft with this id for a send or a discard
    /// by this editor: the token to give it back with, or `nil` when
    /// another operation owns the draft (`ComposeCenter.take`). An
    /// editor without this callback owns whatever it asks for.
    @ObservationIgnored var takeDraft: (@MainActor (Int64) -> UUID?)?
    /// Gives back the saved draft taken with `takeDraft`.
    @ObservationIgnored var giveDraftBack: (@MainActor (Int64, UUID) -> Void)?
    /// The saved draft this editor's send or discard owns, with its token.
    @ObservationIgnored var ownedDraft: (id: Int64, token: UUID?)?
    /// Called when the editor leaves the screen: its box was left
    /// (`beginClose()`) or its window closed (`ComposeCenter.closeWindow`).
    @ObservationIgnored var onLeft: (@MainActor (ComposeModel) -> Void)?
    /// The core refused a send because the sender is another than this
    /// editor showed: the app reads the accounts and the signing again.
    @ObservationIgnored var onSenderChanged: (@MainActor () -> Void)?
    /// Called when the saved draft with this id is gone through this
    /// editor: sent, discarded, or deleted as an erased reply.
    @ObservationIgnored var onDraftGone: (@MainActor (Int64) -> Void)?
    /// Whether a discard is under way: nothing is sent meanwhile.
    @ObservationIgnored var isDiscarding: Bool = false
    /// Called after a save failed (`saveError` holds why).
    @ObservationIgnored var onSaveFailed: (@MainActor (ComposeModel) -> Void)?
    /// Called after the draft was discarded, so the app can offer undo.
    @ObservationIgnored var onDiscarded: (@MainActor (ComposeModel) -> Void)?
    /// The message a quick-reply forward was started from; saved drafts are
    /// linked to it (`setDraftForwardOf`) so they reopen on its conversation.
    /// A forward of encrypted mail from the full compose window is linked
    /// too, to know what it answers when it is opened again. `nil` for
    /// everything else (another forward from that window is not linked).
    public internal(set) var forwardOf: UInt64?
    /// The link last stored for the saved draft: (draft, message or `nil`).
    @ObservationIgnored var storedForwardLink: ForwardLink?
    /// Whether the draft had been saved when it was discarded (undo saves it again).
    public internal(set) var wasSavedWhenDiscarded: Bool = false
    /// Delay between the last edit and the autosave.
    @ObservationIgnored let autosaveDelay: Duration
    /// The pending autosave; exposed so tests can await it.
    @ObservationIgnored public internal(set) var autosaveTask: Task<Void, Never>?
    /// The running or last save, so saves never overlap.
    @ObservationIgnored var saveChain: Task<Void, Never>?
    /// The saves, closes and discards that have not ended (`beginWork`).
    @ObservationIgnored var savesUnderWay: Int = 0
    /// The sends that have not ended (`beginWork`).
    @ObservationIgnored var sendsUnderWay: Int = 0
    /// The account the save that is with the core now writes to, whatever
    /// account was chosen since: the core may have stored the draft there.
    @ObservationIgnored var savingInAccount: Int64?
    /// The writes of the draft that are with the core now, in an account or without one.
    @ObservationIgnored var writesUnderWay: Int = 0
    /// Called when the editor begins to save, close, discard or send, before
    /// it waits for anything, and when a save goes to the core.
    @ObservationIgnored var onWorkBegun: (@MainActor (ComposeModel) -> Void)?
    /// The mail core, for the extensions.
    @ObservationIgnored var mailService: MailService { service }

    /// Create a compose model.
    ///
    /// - Parameters:
    ///   - draft: The starting draft.
    ///   - accounts: Accounts for the From picker.
    ///   - initialFocus: Where the cursor starts.
    ///   - service: The mail core.
    ///   - previewDebounce: Delay before the preview re-renders.
    ///   - suggestionDebounce: Delay before recipient suggestions are fetched.
    ///   - autosaveDelay: Delay between the last edit and the autosave.
    ///   - savedDraftID: The saved draft this continues, if reopened from Drafts.
    public init(
        draft: ComposeDraft,
        accounts: [AccountInfo],
        initialFocus: ComposeFocus,
        service: MailService,
        previewDebounce: Duration = ComposeModel.defaultPreviewDebounce,
        suggestionDebounce: Duration = RecipientSuggester.defaultDebounce,
        autosaveDelay: Duration = ComposeModel.defaultAutosaveDelay,
        savedDraftID: Int64? = nil
    ) {
        self.autosaveDelay = autosaveDelay
        self.savedDraftID = savedDraftID
        self.suggester = RecipientSuggester(service: service, debounce: suggestionDebounce)
        self.showsCc = !draft.cc.isEmpty
        self.showsBcc = !draft.bcc.isEmpty
        self.id = UUID()
        let draft: ComposeDraft = Self.choosingSignature(draft, accounts: accounts)
        self.draft = draft
        self.initialDraft = draft
        self.startsFresh = savedDraftID == nil
        self.savedContent = savedDraftID == nil ? nil : draft
        self.accounts = accounts
        self.initialFocus = initialFocus
        self.service = service
        self.previewDebounce = previewDebounce
        refreshSigning()
        refreshEncryption()
        vim.images = self
    }

    // MARK: Editing

    /// Whether nothing was changed since the window opened.
    public var isUntouched: Bool {
        draft == initialDraft
    }

    /// Say what a new window or box for this message starts with, so the
    /// draft can be told from one that holds nothing of the user's.
    ///
    /// - Parameter draft: The starting draft, without anything the user wrote.
    func startsFresh(with draft: ComposeDraft) {
        initialDraft = draft
        startsFresh = true
    }


    /// The sending account.
    public var account: AccountInfo? {
        accounts.first { $0.id == draft.accountID }
    }

    /// The address the draft sends from: the one chosen, else the account's default.
    public var currentFrom: SenderAddressInfo? {
        account.map { SenderAddresses.address(draft.fromAddress, of: $0) }
    }

    /// Whether the From line opens a menu: more than one address in all.
    public var canChooseFrom: Bool {
        FromMenu.addressCount(accounts) > (account == nil ? 0 : 1)
    }

    /// The draft as the core's record (what is saved and sent).
    ///
    /// - Returns: The record.
    public func info() -> DraftInfo {
        draft.info()
    }

    /// Open the From menu on the current address (only with more than one address).
    public func openFromMenu() {
        guard canChooseFrom else {
            return
        }
        fromMenu = FromMenu(accounts: accounts, currentAccount: draft.accountID, currentEmail: currentFrom?.email ?? "")
    }

    /// Close the From menu without choosing (Esc, a click outside).
    public func closeFromMenu() {
        fromMenu = nil
    }

    /// Move the menu's highlight (Up -1, Down +1).
    ///
    /// - Parameter delta: Rows to move.
    public func moveFromMenu(_ delta: Int) {
        fromMenu?.move(delta)
    }

    /// Highlight a row under the pointer.
    ///
    /// - Parameter item: The row.
    public func highlightFrom(_ item: FromMenuItem) {
        fromMenu?.highlight(item)
    }

    /// The From menu's keys while it is open: Up and Down move, Return
    /// chooses, Esc closes; other keys behave as usual.
    ///
    /// - Parameter key: The key.
    /// - Returns: The outcome, or `nil` for keys the menu leaves alone.
    func handleFromMenu(_ key: ComposeKey) -> ComposeKeyOutcome? {
        switch key {
        case .up:
            moveFromMenu(-1)
            return .handled
        case .down:
            moveFromMenu(1)
            return .handled
        case .accept:
            chooseHighlightedFrom()
            return .handled
        case .escape:
            closeFromMenu()
            return .handled
        case .tab, .send, .toggleZen, .togglePreview, .toggleEncryption:
            return nil
        }
    }

    /// Choose the highlighted row (Return).
    public func chooseHighlightedFrom() {
        guard let item = fromMenu?.highlighted else {
            return
        }
        chooseFrom(accountID: item.accountID, email: item.email)
    }

    /// Send from an address: one of another account switches the sending
    /// account too (and its signature); the choice is kept with the draft.
    ///
    /// - Parameters:
    ///   - accountID: The address's account.
    ///   - email: The address.
    public func chooseFrom(accountID: Int64, email: String) {
        setAccount(accountID)
        draft.fromAddress = email
        fromMenu = nil
    }

    /// The window title: the subject, or "New Message".
    public var title: String {
        draft.subject.isEmpty ? "New Message" : draft.subject
    }

    /// Change an address field; a real change clears the send error.
    ///
    /// - Parameters:
    ///   - field: Which field.
    ///   - text: Its new text.
    public func setAddresses(_ field: AddressField, _ text: String) {
        // A field re-reporting its unchanged text (focus moving) keeps the error.
        if text != addresses(field) {
            sendError = nil
            if recipientSelection?.field == field {
                clearRecipientSelection()
            }
        }
        store(text, in: field)
        suggester.update(field: field, token: RecipientTokens.trailing(text), exclude: allAddresses())
    }

    /// Keep a person's name, for their chip.
    ///
    /// - Parameter person: The person; one without a name changes nothing.
    func remember(_ person: Person) {
        guard let name = person.name, !name.isEmpty else {
            return
        }
        knownPeople.removeAll { SenderAddresses.same($0.email, person.email) }
        knownPeople.append(Person(name: name, email: person.email))
    }

    /// Accept the highlighted suggestion into its field, followed by ", ".
    ///
    /// - Returns: `true` when a suggestion was accepted.
    @discardableResult
    public func acceptSuggestion() -> Bool {
        guard let person = suggester.selected, let field = suggester.field else {
            return false
        }
        remember(person)
        store(RecipientTokens.accepting(person.email, in: addresses(field)), in: field)
        suggester.dismiss()
        return true
    }

    /// Accept the highlighted suggestion with a key (Return, Tab, a comma),
    /// unless the list is behind what is typed and no longer fits it
    /// (`RecipientSuggester.selected(for:)`).
    ///
    /// - Parameter field: The field being typed in.
    /// - Returns: `true` when a suggestion was accepted.
    private func acceptSuggestionForTyping(in field: AddressField) -> Bool {
        guard suggester.field == field, suggester.selected(for: typing(in: field)) != nil else {
            return false
        }
        return acceptSuggestion()
    }

    /// The name an address had among the suggestions, when it was picked there.
    ///
    /// - Parameter address: The address.
    /// - Returns: The name; `nil` for an address that was typed.
    func knownName(of address: String) -> String? {
        knownPeople.first { SenderAddresses.same($0.email, address) }?.name
    }

    /// The finished entries of a field, for its chips.
    ///
    /// - Parameter field: Which field.
    /// - Returns: Each entry with the label to show (a known name, else the entry).
    public func chips(in field: AddressField) -> [RecipientChip] {
        RecipientTokens.committed(addresses(field)).map { entry in
            let address: String? = AddressList.address(in: entry)
            let name: String? = address.flatMap(knownName(of:))
            return RecipientChip(entry: entry, label: name ?? address ?? entry, isValid: address != nil)
        }
    }

    /// The token being typed in a field.
    ///
    /// - Parameter field: Which field.
    /// - Returns: The text after the chips.
    public func typing(in field: AddressField) -> String {
        RecipientTokens.trailing(addresses(field))
    }

    /// Replace the token being typed in a field (the field's text input).
    ///
    /// - Parameters:
    ///   - token: The new token; a separator in it finishes the entry.
    ///   - field: Which field.
    public func setTyping(_ token: String, in field: AddressField) {
        setAddresses(field, RecipientTokens.replacingTrailing(in: addresses(field), with: token))
    }

    /// Finish the token being typed in a field (Return, Tab or a comma in
    /// an address input): the highlighted suggestion, else the token when
    /// it is a valid address. Anything else stays as typed.
    ///
    /// - Parameter field: Which field.
    /// - Returns: `true` when a chip was added.
    @discardableResult
    public func commitTyping(in field: AddressField) -> Bool {
        if acceptSuggestionForTyping(in: field) {
            return true
        }
        let token: String = typing(in: field).trimmingCharacters(in: .whitespaces)
        guard !token.isEmpty, AddressList.address(in: token) != nil else {
            return false
        }
        store(RecipientTokens.accepting(token, in: addresses(field)), in: field)
        sendError = nil
        suggester.dismiss()
        return true
    }

    /// Type into a field's address input: a comma or semicolon finishes the
    /// entry as `commitTyping` does (a selected suggestion or a valid
    /// address becomes a chip); after an invalid entry the separator is dropped.
    /// Pasted text with several addresses makes a chip of each, one that is
    /// not valid included (marked as such); what follows the last separator
    /// stays typed.
    ///
    /// - Parameters:
    ///   - text: The input's new text.
    ///   - field: Which field.
    public func typeAddress(_ text: String, in field: AddressField) {
        guard let separator = text.rangeOfCharacter(from: RecipientTokens.separators) else {
            setTyping(text, in: field)
            return
        }
        let rest: String = String(text[separator.upperBound...])
        let entries: [String] = RecipientTokens.committed(text)
        if !rest.trimmingCharacters(in: RecipientTokens.separators.union(.whitespaces)).isEmpty,
            (entries + [RecipientTokens.trailing(text)]).contains(where: { AddressList.address(in: $0) != nil })
        {
            store(addresses(field, committing: entries), in: field)
            sendError = nil
            setTyping(RecipientTokens.trailing(text), in: field)
            return
        }
        let before: String = String(text[..<separator.lowerBound])
        store(RecipientTokens.replacingTrailing(in: addresses(field), with: before), in: field)
        commitTyping(in: field)
    }

    /// A field's text with entries in place of the token being typed.
    ///
    /// - Parameters:
    ///   - field: Which field.
    ///   - entries: The finished entries to add.
    /// - Returns: The new field text, with nothing being typed.
    private func addresses(_ field: AddressField, committing entries: [String]) -> String {
        entries.reduce(addresses(field)) { text, entry in RecipientTokens.accepting(entry, in: text) }
    }

    /// Remove the last chip of a field (Backspace in its empty input).
    ///
    /// - Parameter field: Which field.
    /// - Returns: `true` when a chip was removed.
    @discardableResult
    public func removeLastChip(in field: AddressField) -> Bool {
        let count: Int = chips(in: field).count
        guard count > 0, typing(in: field).isEmpty else {
            return false
        }
        removeChip(at: count - 1, in: field)
        return true
    }

    /// Leave a field's address input: a valid typed address becomes a chip,
    /// anything else typed is dropped, and the suggestions close.
    ///
    /// - Parameter field: Which field.
    public func finishTyping(in field: AddressField) {
        if !commitTyping(in: field), !typing(in: field).isEmpty {
            store(RecipientTokens.replacingTrailing(in: addresses(field), with: ""), in: field)
        }
        suggester.dismiss()
    }

    /// A compose window's address field lost the keyboard (a click
    /// elsewhere, Tab, the Cc toggle): its suggestions close without one
    /// being taken, and a valid typed address becomes a chip. Text that is
    /// not an address stays as typed, unlike in `finishTyping`.
    ///
    /// - Parameter field: The field that lost the keyboard.
    public func leaveAddressField(_ field: AddressField) {
        if suggester.field == field {
            suggester.dismiss()
        }
        commitTyping(in: field)
    }

    /// Remove a chip.
    ///
    /// - Parameters:
    ///   - index: The chip's position.
    ///   - field: Which field.
    public func removeChip(at index: Int, in field: AddressField) {
        store(RecipientTokens.removing(at: index, in: addresses(field)), in: field)
    }

    /// Show the Cc or Bcc row.
    ///
    /// - Parameter field: `.cc` or `.bcc`; `.to` is always shown.
    public func reveal(_ field: AddressField) {
        switch field {
        case .to:
            return
        case .cc:
            showsCc = true
        case .bcc:
            showsBcc = true
        }
    }

    /// Close the Cc or Bcc row when nothing is left in it.
    ///
    /// - Parameter field: The field; To always shows.
    func closeRowIfEmpty(_ field: AddressField) {
        guard addresses(field).isEmpty else {
            return
        }
        switch field {
        case .to:
            return
        case .cc:
            showsCc = false
        case .bcc:
            showsBcc = false
        }
    }

    /// Ask the editor to apply a formatting action to its selection (a
    /// toolbar button); the editor takes the keyboard.
    ///
    /// - Parameter format: The action.
    public func format(_ format: MarkdownFormat) {
        formatRequest = MarkdownFormatRequest(format: format, id: (formatRequest?.id ?? 0) + 1)
    }

    /// Turn Zen mode on or off (`⌘.`).
    public func toggleZen() {
        isZen.toggle()
        showsRecipientsInZen = isZen && recipientCount == 0
        if !isZen, initialFocus == .to, recipientCount > 0 {
            // The full editor that takes Zen's place starts in the text.
            initialFocus = .body
        }
        isZenOriginalOpen = false
        cancelRecipientDrag()
        clearRecipientSelection()
        suggester.dismiss()
        // The preview moves to a new web view: give it the current text at once.
        schedulePreview(immediately: true)
    }

    /// Turn Zen mode on or off, unless it is so already.
    ///
    /// - Parameter isOn: Whether it is to be on.
    func setZen(_ isOn: Bool) {
        if isZen != isOn {
            toggleZen()
        }
    }

    /// Handle a compose key.
    ///
    /// In an address field of a compose window Return finishes the entry
    /// (`commitTyping`: the highlighted suggestion, else a valid typed
    /// address becomes a chip) and is always used up, so the field keeps the
    /// keyboard with nothing selected. Tab finishes it the same way: after a
    /// suggestion it is used up, after a typed address or text that is not
    /// one it goes on to move the keyboard. Elsewhere both only accept a
    /// suggestion.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - field: The address field of a compose window that has the
    ///     keyboard; `nil` elsewhere (the subject, the text, the quick reply,
    ///     which has its own address keys).
    /// - Returns: What the window should do.
    public func handle(_ key: ComposeKey, typingIn field: AddressField? = nil) -> ComposeKeyOutcome {
        if fromMenu != nil, let outcome = handleFromMenu(key) {
            return outcome
        }
        if templates.isMenuOpen, let outcome = handleTemplatesMenu(key) {
            return outcome
        }
        switch key {
        case .escape:
            if escapeRecipients() {
                return .handled
            }
            if suggester.isShowing {
                suggester.dismiss()
                return .handled
            }
            // With Vim mode Esc in the text is the text's own.
            return vim.hasKeyboard ? .ignored : .close
        case .up:
            guard suggester.isShowing else { return .ignored }
            suggester.move(by: -1)
            return .handled
        case .down:
            guard suggester.isShowing else { return .ignored }
            suggester.move(by: 1)
            return .handled
        case .accept:
            guard let field else {
                return acceptSuggestion() ? .handled : .ignored
            }
            commitTyping(in: field)
            return .handled
        case .tab:
            guard let field else {
                return acceptSuggestion() ? .handled : .ignored
            }
            if acceptSuggestionForTyping(in: field) {
                return .handled
            }
            commitTyping(in: field)
            return .ignored
        case .send:
            startSend()
            return .handled
        case .toggleZen:
            toggleZen()
            return .handled
        case .togglePreview:
            if isZen {
                toggleZen()
            }
            togglePreview()
            return .handled
        case .toggleEncryption:
            guard encryptionLock != nil else { return .ignored }
            Task { await self.toggleEncryption() }
            return .handled
        }
    }

    /// Words in the body, for the Zen footer.
    public var wordCount: Int {
        draft.markdown.split(whereSeparator: { $0.isWhitespace }).count
    }

    /// Store a field's text without touching suggestions.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - field: Which field.
    private func store(_ text: String, in field: AddressField) {
        switch field {
        case .to:
            draft.to = text
        case .cc:
            draft.cc = text
        case .bcc:
            draft.bcc = text
        }
    }

    /// Change the text of several address fields at once; the send error goes.
    ///
    /// - Parameter texts: The new text by field.
    func setFields(_ texts: [AddressField: String]) {
        var changed: ComposeDraft = draft
        for (field, text) in texts {
            switch field {
            case .to:
                changed.to = text
            case .cc:
                changed.cc = text
            case .bcc:
                changed.bcc = text
            }
        }
        sendError = nil
        draft = changed
    }

    /// Every address already in the draft. A list, since a set of strings
    /// takes two spellings of an accented letter for one.
    ///
    /// - Returns: The addresses.
    private func allAddresses() -> [String] {
        AddressField.allCases.flatMap { AddressList.parse(addresses($0)).addresses }
    }

    /// The text of an address field.
    ///
    /// - Parameter field: Which field.
    /// - Returns: The text as typed.
    public func addresses(_ field: AddressField) -> String {
        switch field {
        case .to:
            return draft.to
        case .cc:
            return draft.cc
        case .bcc:
            return draft.bcc
        }
    }

    /// Entries of a field that are not addresses. While typing, the entry
    /// being typed is not judged until a separator follows it or the user sends.
    ///
    /// - Parameter field: Which field.
    /// - Returns: The invalid entries.
    public func invalidEntries(in field: AddressField) -> [String] {
        AddressList.parse(addresses(field), includeTrailing: sendAttempted).invalid
    }

    /// Change the subject.
    ///
    /// - Parameter subject: The new subject.
    public func setSubject(_ subject: String) {
        draft.subject = subject
    }

    /// Change the body and schedule a preview render.
    ///
    /// - Parameter markdown: The new body.
    public func setMarkdown(_ markdown: String) {
        guard !markdown.utf8.elementsEqual(draft.markdown.utf8) else {
            return
        }
        draft.markdown = markdown
    }

    /// Switch the sending account; an untouched signature is swapped for the
    /// new account's, in the place the new account puts it (see
    /// `ComposeDraft.swappingSignature`). "Add signature" starts over: the
    /// new account's own choices decide whether this kind of mail is signed.
    ///
    /// - Parameter accountID: The new account.
    public func setAccount(_ accountID: Int64) {
        guard accountID != draft.accountID, let new = accounts.first(where: { $0.id == accountID }) else {
            return
        }
        let adds: Bool = new.signs(draft.kind)
        // A reply that carries its original apart from the text is laid out as a forward.
        let kind: DraftKind = draft.textKind
        var updated: ComposeDraft = draft
        updated.markdown = ComposeDraft.swappingSignature(
            in: draft.markdown, kind: kind, from: writtenSignature, to: new.draftSignature(for: kind, adds: adds))
        updated.addsSignature = adds
        updated.accountID = accountID
        // Another account sends from its own default until an address is chosen.
        updated.fromAddress = nil
        draft = updated
    }

    // MARK: Preview

    /// Show or hide the live preview; showing renders it at once.
    public func togglePreview() {
        showsPreview.toggle()
        if showsPreview {
            schedulePreview(immediately: true)
        } else {
            previewTask?.cancel()
        }
    }

    /// Render the preview after the debounce (only while it is shown).
    ///
    /// - Parameter immediately: Skip the debounce.
    func schedulePreview(immediately: Bool = false) {
        guard showsPreview else {
            return
        }
        previewTask?.cancel()
        let delay: Duration = immediately ? .zero : previewDebounce
        let service: MailService = self.service
        previewTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let markdown = self?.draft.markdown else {
                return
            }
            let document: String? = try? await Background.run { service.previewMarkdown(markdown: markdown) }
            guard !Task.isCancelled, let self, let document else {
                return
            }
            self.previewDocument = InlineImages.previewDocument(document)
        }
    }

    // MARK: Sending and closing

    /// Validate and queue the message off the main thread; a reply names
    /// its message in `inReplyTo` and a forward in `forwardOf`, so the core
    /// shows it in that conversation.
    ///
    /// On success the phase becomes `.sent` (the window closes) and `onSent`
    /// runs; on failure the error is kept and the window stays open. A
    /// draft whose text mentions a file it does not carry is held back once
    /// (`AttachmentWarning.decide`): nothing is queued, and the next press
    /// sends it, at the Send Later time first picked unless a new one is given.
    /// A change of the sender or the recipients since the press stops
    /// it too, without an error (`SendEnvelope`); the core queues only
    /// from the address, and with the signature, shown at the press.
    ///
    /// - Parameters:
    ///   - scheduled: When to send it ("Send Later"); `nil` sends now, after the undo-send delay
    ///     (or at the time a held-back Send Later pick chose).
    ///   - press: What the editor showed when Send was pressed; `nil` for what it shows now.
    /// - Returns: The outbox id, or `nil` when validation or sending failed.
    @discardableResult
    public func send(at scheduled: Date? = nil, pressed press: SendPress? = nil) async -> Int64? {
        // A Send already being checked for a missing attachment counts as this one.
        // A draft that is being discarded, or was (until its undo brings it back), is not sent.
        guard phase == .editing, !attachmentWarning.isChecking, !encryption.isChecking, !isDiscarding, !isDiscarded else {
            return nil
        }
        // The message goes from and to whom the editor showed when Send
        // was pressed. When that has changed, or changes while this send
        // waits, it stops, and Send is pressed again for the new envelope.
        let press: SendPress = press ?? sendPress
        let pressed: SendEnvelope = press.envelope
        guard sendEnvelope == pressed else {
            return nil
        }
        sendAttempted = true
        if let problem = validationProblem() {
            sendError = problem
            return nil
        }
        sendError = nil
        beginWork(.sending)
        defer { endWork(.sending) }
        // A message that is to be encrypted and cannot be stays here, with
        // the reason shown; it is never sent unencrypted instead.
        guard await encryptionAllowsSend(), phase == .editing, !isDiscarding, !isDiscarded, sendEnvelope == pressed else {
            return nil
        }
        guard case .send(let sendAt) = await attachmentDecision(scheduled: scheduled), phase == .editing, !isDiscarding,
            !isDiscarded, sendEnvelope == pressed
        else {
            return nil
        }
        // From here to the end of the send this editor owns the saved
        // draft: nothing else opens, queues or deletes it, and a draft
        // another operation owns (Undo of Cancel) is not sent from here.
        guard ownDraft() else {
            return nil
        }
        defer { disownDraft() }
        phase = .sending
        // A Trash that failed before is not tried again once this is sent.
        failedDiscardOf = nil
        autosaveTask?.cancel()
        // A first save still running gives the draft its id: it is
        // taken where that id is set (`performSave`), before anyone
        // else can learn of the draft.
        await saveChain?.value
        // The draft may have its id only now: nothing is queued from a
        // draft this send does not own.
        guard ownDraft(), var record = await sendingRecord(press, sendAt: sendAt) else {
            editAgain()
            return nil
        }
        record.expectedSender = press.sender
        let info: DraftInfo = record
        let service: MailService = self.service
        let savedID: Int64? = savedDraftID ?? keptID
        // Read now: a change of the preference applies to the next send only.
        let undoSeconds: Int = max(0, undoSendSeconds())
        // Nothing waited since the record was made: it holds every edit taken.
        handOff()
        do {
            let outboxID: Int64 = try await Background.run {
                if let sendAt {
                    // "Send Later": held in the Outbox until the time, with no undo-send window.
                    return try service.sendScheduled(
                        draft: info, savedDraftId: savedID, sendAt: Int64(sendAt.timeIntervalSince1970.rounded(.up)))
                }
                return try service.send(draft: info, savedDraftId: savedID, undoSeconds: UInt32(undoSeconds))
            }
            sentUndoSeconds = sendAt == nil ? undoSeconds : 0
            sentScheduledFor = sendAt
            // The core deleted the saved draft once the message was queued.
            if let savedID {
                onDraftTouched?(savedID)
            }
            if let savedID {
                onDraftGone?(savedID)
            }
            letGoOfKept()
            savedDraftID = nil
            lastSavedAt = nil
            phase = .sent(outboxID: outboxID)
            takeBack()
            onDraftsChanged?()
            onSent?(self, outboxID)
            return outboxID
        } catch RimuError.SenderChanged {
            // The default address, an alias or the signing changed, and
            // this editor may not know yet: it shows the sender anew.
            editAgain()
            onSenderChanged?()
            return nil
        } catch {
            editAgain()
            sendError = "Could not send: \(ErrorText.describe(error))"
            return nil
        }
    }

    /// Press Send: what the editor shows is taken now, and the message is
    /// queued by a task (`send(at:pressed:)`).
    ///
    /// - Parameter scheduled: The Send Later time chosen, or `nil` for Send.
    public func startSend(at scheduled: Date? = nil) {
        let press: SendPress = sendPress
        Task { await self.send(at: scheduled, pressed: press) }
    }

    /// What the editor shows now, for a Send pressed now.
    public var sendPress: SendPress {
        SendPress(
            envelope: sendEnvelope, sender: currentFrom.map { ShownSender(email: $0.email, signing: signing) },
            failedAdditions: failedAdditions)
    }

    /// Who the message is from and goes to, as the editor shows it now.
    private var sendEnvelope: SendEnvelope {
        SendEnvelope(draft, from: currentFrom?.email, forwardOf: forwardOf)
    }

    /// The record to queue, with its files prepared. The files take a
    /// while (smaller copies of images); a draft edited meanwhile, also
    /// when the edit was taken back, is taken again, so the text and the
    /// files are of one moment and what the editor holds at the end.
    ///
    /// Text, a subject or files other than those the Send was checked
    /// with are checked too (a field left to fill in, a missing file).
    ///
    /// - Parameters:
    ///   - press: What the editor showed when Send was pressed.
    ///   - sendAt: The Send Later time, or `nil`.
    /// - Returns: The record, or `nil` when the sender or the recipients
    ///   changed (no record is ever made of another envelope), the
    ///   check holds the message back or a file, an image or a template
    ///   is still being added, or could not be (`sendError` says so).
    private func sendingRecord(_ press: SendPress, sendAt: Date?) async -> DraftInfo? {
        let pressed: SendEnvelope = press.envelope
        let failures: Int = press.failedAdditions
        while sendEnvelope == pressed {
            switch await additionsEnded(since: failures) {
            case .ended:
                break
            case .stillAdding:
                sendError = "Could not send: \(Self.stillAdding)"
                return nil
            case .failed(let reason):
                sendError = reason
                return nil
            }
            guard attachmentWarning.allows(attachmentCheckInput) else {
                guard
                    await attachmentWarning.allowsChange(
                        scheduled: sendAt, input: { attachmentCheckInput }, service: service)
                else {
                    return nil
                }
                // The draft may have changed during the check: it is taken after it.
                continue
            }
            let taken: Int = draftRevision
            var record: DraftInfo = draft.info()
            // A quick-reply forward names its message here even when its draft was not started as one.
            record.forwardOf = forwardOf ?? record.forwardOf
            // Images set to "Reduce file size" go out as their smaller copies.
            record.attachments = await sendingFiles()
            if draftRevision == taken, sendEnvelope == pressed, !isAdding, failedAdditions == failures,
                attachmentWarning.allows(attachmentCheckInput)
            {
                return record
            }
        }
        return nil
    }

    /// Return to editing after a send, or a hold for one, that queued nothing. Autosave was
    /// stopped for the send: an edit made meanwhile is saved by it now.
    func editAgain() {
        phase = .editing
        takeBack()
        if hasUnsavedEdit {
            scheduleAutosave()
        }
    }

    /// The message goes to the core: no edit is taken until its answer.
    func handOff() {
        isHandedOff = true
    }

    /// The core answered.
    func takeBack() {
        isHandedOff = false
        let waiters: [CheckedContinuation<Void, Never>] = handOffWaiters
        handOffWaiters = []
        waiters.forEach { $0.resume() }
    }

    /// Wait while the message is with the core: a file read meanwhile
    /// goes into the draft once that takes edits again.
    ///
    /// - Returns: Whether it does; `false` once the message was queued.
    func handOffEnded() async -> Bool {
        while isHandedOff {
            await withCheckedContinuation { handOffWaiters.append($0) }
        }
        return acceptsEdits
    }

    /// Return to editing after the send was undone; the draft is kept.
    public func reopenAfterUndo() {
        phase = .editing
        isDiscarded = false
        sendError = nil
    }

    /// React to a change of the draft: re-render the preview, schedule an
    /// autosave and check again for a missing attachment.
    ///
    /// - Parameter old: The draft before the change.
    private func draftDidChange(from old: ComposeDraft) {
        schedulePreview()
        scheduleAutosave()
        encryptionDraftChanged(from: old)
        attachmentDraftChanged(from: old)
        templateDraftChanged(from: old)
    }

    /// The send error when the draft has no recipient at all.
    public static let noRecipientProblem: String = "Add at least one recipient."

    /// The number of valid recipients in To, Cc and Bcc.
    public var recipientCount: Int {
        AddressField.allCases.reduce(0) { $0 + AddressList.parse(addresses($1)).addresses.count }
    }

    /// Whether a send was refused for having no recipient and there is
    /// still none (the quick reply's "Add a recipient" state); adding one
    /// ends it.
    public var needsRecipient: Bool {
        sendError == Self.noRecipientProblem && recipientCount == 0
    }

    /// Why the draft cannot be sent, if it cannot.
    ///
    /// - Returns: A short message, or `nil` when it can be sent.
    func validationProblem() -> String? {
        let fields: [(String, AddressField)] = [("To", .to), ("Cc", .cc), ("Bcc", .bcc)]
        for (name, field) in fields {
            let invalid: [String] = AddressList.parse(addresses(field)).invalid
            if !invalid.isEmpty {
                return "\(name): not an address: \(invalid.joined(separator: ", "))"
            }
        }
        if recipientCount == 0 {
            return Self.noRecipientProblem
        }
        if account == nil {
            return "Choose an account to send from."
        }
        return nil
    }
}
