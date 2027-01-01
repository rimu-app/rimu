import Foundation
import RimuCore
import RimuUI

/// An in-memory `MailService` for view model tests.
///
/// Mailboxes hold ordered message ids; actions return ids that `undo` can
/// revert. Every call records whether it ran on the main thread, so tests can
/// check that the models keep the bridge off it. It never touches disk or network.
final class FakeMailService: MailService, @unchecked Sendable {
    /// Guards all mutable state.
    private let lock: NSLock = NSLock()
    /// The mail rules (see `FakeMailService+Rules.swift`).
    let ruleStore: FakeRuleStore = FakeRuleStore()
    /// The saved searches (see `FakeMailService+SavedSearches.swift`).
    let savedSearchStore: FakeSavedSearchStore = FakeSavedSearchStore()
    /// The missing attachment check (see `FakeMailService+AttachmentMention.swift`).
    let attachmentMentions: FakeAttachmentMentionStore = FakeAttachmentMentionStore()
    /// Raw messages, header lists and opened files (see `FakeMailService+MessageSource.swift`).
    let messageSource: FakeMessageSourceStore = FakeMessageSourceStore()
    /// What was copied as Markdown (see `FakeMailService+CopiedMarkdown.swift`).
    let copiedMarkdownStore: FakeCopiedMarkdownStore = FakeCopiedMarkdownStore()
    /// Templates and their files (see `FakeMailService+Templates.swift`).
    let templateStore: FakeTemplateStore = FakeTemplateStore()
    /// The user's keys and the search choice (see `FakeMailService+Encryption.swift`).
    let encryptionStore: FakeEncryptionStore = FakeEncryptionStore()
    /// Each account's choice to sign outgoing mail and who can sign.
    let outgoingSigningStore: FakeOutgoingSigningStore = FakeOutgoingSigningStore()
    /// Whose keys there are to encrypt to (see `FakeMailService+OutgoingEncryption.swift`).
    let outgoingEncryptionStore: FakeOutgoingEncryptionStore = FakeOutgoingEncryptionStore()
    /// Backup files and automatic backups (see `FakeMailService+Backup.swift`).
    let backupStore: FakeBackupStore = FakeBackupStore()
    /// Batches on whole mailboxes (see `FakeMailService+Batches.swift`).
    let batches: FakeBatchStore = FakeBatchStore()
    /// The search for an address's servers (see `FakeMailService+FindServers.swift`).
    let serverSearches: FakeServerSearchStore = FakeServerSearchStore()

    /// The accounts.
    private var accountList: [AccountInfo] = []
    /// Mailboxes by account.
    private var mailboxList: [Int64: [MailboxInfo]] = [:]
    /// One filtered conversation list request.
    struct FilteredCall: Equatable {
        /// The filters asked for.
        let filter: ListFilter
        /// The threads asked to stay listed.
        let keepThreads: [Int64]
    }
    /// Every filtered conversation list request, in order.
    private(set) var filteredCalls: [FilteredCall] = []
    /// Ordered message ids by mailbox.
    private var contents: [Int64: [UInt64]] = [:]
    /// All messages by id.
    private var messagesByID: [UInt64: MessageRow] = [:]
    /// Names passed to `createMailbox`, in order.
    private(set) var createdMailboxes: [String] = []
    /// When set, `createMailbox` throws it (the server refused the name).
    var createMailboxError: RimuError?
    /// When set, `createMailboxIn`, `renameMailbox` and `deleteMailbox` throw it (the server refused).
    var folderError: RimuError?
    /// Done at the start of the next `deleteMailbox`: what changed while it waited for its turn.
    var beforeNextDelete: (() -> Void)?
    /// What `mailboxDeleteSummary` reports, by mailbox; else it counts the fake's own content.
    var deleteSummaries: [Int64: FolderDeleteSummary] = [:]
    /// The server's number of a folder's mailbox (UIDVALIDITY); 1 where none is set.
    var uidValidities: [Int64: UInt32] = [:]
    /// What the deletes were asked with, in order.
    private(set) var deleteApprovals: [FolderDeleteSummary] = []
    /// The folder calls, in order: "create <parent id or top> <name>", "rename <id> <name>", "delete <id>".
    private(set) var folderCalls: [String] = []
    /// Holds a conversation list read after it was taken (see `FakeListHold`).
    let listHold: FakeListHold = FakeListHold()
    /// Holds the next call, whichever it is, before it does anything.
    let callHold: FakeListHold = FakeListHold()
    /// Holds a read of an account's folders after they were taken.
    let mailboxesHold: FakeListHold = FakeListHold()
    /// Undo closures by action id.
    private var undoActions: [Int64: () -> Void] = [:]
    /// The next action id.
    private var nextActionID: Int64 = 1
    /// Messages whose move waits for the server (`setUnconfirmed`).
    private var unconfirmedIDs: Set<UInt64> = []
    /// Search hits by exact query.
    private var searchHits: [String: [UInt64]] = [:]
    /// Where a query finds them; a query without an entry finds all of them always.
    private var searchScopes: [String: FakeSearchScope] = [:]
    /// Where `archive` and `trash` put messages, which are in no mailbox
    /// here from then on, as in the core until the server confirms the move.
    private var pendingMoves: [UInt64: MailboxKind] = [:]
    /// The mailbox of the same account each of `pendingMoves` went to, where it has one.
    private var pendingMailboxes: [UInt64: Int64] = [:]
    /// Hits found by meaning alone, by query.
    private var meaningOnlyHits: [String: Set<UInt64>] = [:]
    /// The corrected words a query reports.
    private var searchCorrections: [String: [SearchCorrection]] = [:]
    /// Errors to throw from `sync`, by account id (once).
    private var syncErrors: [Int64: Error] = [:]
    /// The accounts `sync` was called for, in order.
    private var syncLog: [Int64] = []
    /// Scripted progress for the next sync, by account id.
    private var syncScripts: [Int64: [SyncStep]] = [:]
    /// Seconds between scripted progress steps.
    private var syncStepDelay: TimeInterval = 0.01
    /// Header details by message id (defaults are made up when absent).
    private var detailsByID: [UInt64: MessageDetailsInfo] = [:]
    /// Rendered documents set by `setDocument`, by message id.
    private var documentsByID: [UInt64: String] = [:]
    /// The error `send` throws, if set.
    private var sendError: Error?
    /// The outbox, all accounts.
    private var outboxEntries: [(account: Int64, entry: OutboxEntry)] = []
    /// The drafts behind outbox entries, by outbox id.
    private var outboxDrafts: [Int64: DraftInfo] = [:]
    /// Threads set for outbox entries by `setOutgoingThread`, by outbox id.
    private var outgoingThreads: [Int64: Int64] = [:]
    /// Recipients with names, by outbox id.
    private var outgoingPeople: [Int64: [Person]] = [:]
    /// When the fake queues messages (Unix seconds).
    var outboxClock: Int64 = 1_700_000_000
    /// The next outbox id.
    private var nextOutboxID: Int64 = 100
    /// What `storageStats` returns.
    private var stats: StorageStats = StorageStats(messages: 0, unindexed: 0, bytes: 0)
    /// Messages whose sender nobody vouches for (`isSenderVerified`).
    private var unverifiedSenders: Set<UInt64> = []
    /// Cached logos `senderLogo` answers, by domain (absent: none cached, lookup due).
    private var cachedLogos: [String: SenderLogoState] = [:]
    /// What `fetchSenderLogo` finds, by domain and whether BIMI was skipped.
    private var foundLogos: [String: [Bool: SenderLogo]] = [:]
    /// `fetchSenderLogo` calls, in order.
    private var logoFetches: [(domain: String, skipBimi: Bool)] = []
    /// What `refreshTrackerList` returns, in turn (the last one repeats).
    private var trackerListRefreshes: [TrackerListRefresh] = []
    /// Messages waiting to be indexed for meaning, and messages in the index.
    private var meaningBacklog: (remaining: UInt64, indexed: UInt64) = (0, 0)
    /// Whether `embedStep` indexes nothing, as when a search goes first.
    private var embedYields: Bool = false
    /// The error `embedStep` throws, if set.
    private var embedError: Error?
    /// The `maxMessages` of each `embedStep` call, in order.
    private var embedStepSizes: [UInt32] = []
    /// The files `recognizeScansStep` hands over, first to last.
    private var scansToRead: [ScannedFile] = []
    /// What the recognizer answered, in order.
    private var scanAnswers: [RecognizedText] = []
    /// The error `recognizeScansStep` throws, if set.
    private var scanError: Error?
    /// Whether the search model counts as complete on disk.
    private var searchModelOnDisk: Bool = true
    /// Whether the core searches by meaning.
    private var searchByMeaningOn: Bool = false
    /// The progress steps a download reports, as bytes on disk.
    private var searchModelSteps: [UInt64] = []
    /// The error `downloadSearchModel` throws, if set.
    private var searchModelError: Error?
    /// Whether a download ends as stopped instead of completing.
    private var searchModelStops: Bool = false
    /// A gate holding a download open after its progress, if set.
    private var searchModelGate: DispatchSemaphore?
    /// How many downloads were started.
    private var searchModelDownloadCount: Int = 0
    /// Configured servers by account id.
    private var servers: [Int64: ServerInfo] = [:]
    /// Sender aliases by account, in the order added.
    private var aliases: [Int64: [SenderAddressInfo]] = [:]
    /// Each account's default sender address, when not its own.
    private var defaultSenders: [Int64: String] = [:]
    /// The error message actions (archive, trash, star, read) throw, if set.
    private var actionError: Error?
    /// Thrown by `archiveThread` alone (`failArchive`).
    private var archiveError: Error?
    /// Saved drafts `draftForMessage` answers, by message id.
    private var draftsForMessages: [UInt64: Int64] = [:]
    /// Messages passed to `draftForMessage`, in order.
    private(set) var draftRequests: [UInt64] = []
    /// Accounts passed to `deliver`, in order.
    private(set) var deliverCalls: [Int64] = []
    /// Scripted delivery counts, by account id (once).
    private var deliverSummaries: [Int64: DeliverySummary] = [:]
    /// Scripted delivery errors, by account id (once).
    private var deliverErrors: [Int64: Error] = [:]
    /// Gates holding deliveries open, by account id.
    private var deliverGates: [Int64: DispatchSemaphore] = [:]
    /// Deliveries running now, by account id.
    private var deliveriesRunning: [Int64: Int] = [:]
    /// The most deliveries that ran at once, by account id.
    private var maxConcurrentDeliveries: [Int64: Int] = [:]
    /// Gates holding syncs open, by account id.
    private var syncGates: [Int64: DispatchSemaphore] = [:]
    /// Syncs running now, by account id.
    private var syncsRunning: [Int64: Int] = [:]
    /// The most syncs that ran at once, by account id.
    private var maxConcurrentSyncs: [Int64: Int] = [:]
    /// Summaries for the next sync, by account id (once).
    private var syncSummaries: [Int64: SyncSummary] = [:]

    /// Attachment files by message id, in detail order.
    private var attachmentFiles: [UInt64: [AttachmentFile]] = [:]
    /// The address book for `suggestRecipients`.
    private var addressBook: [Person] = []

    /// The details `contactDetails` answers with, by lower-cased address.
    private var contacts: [String: ContactDetails] = [:]

    /// Queries received by `suggestRecipients`, in order.
    private(set) var suggestionQueries: [String] = []
    /// Drafts received by `send`, in order.
    private(set) var sentDrafts: [DraftInfo] = []
    /// The saved draft ids passed to `send`, in order.
    private(set) var sentSavedDraftIDs: [Int64?] = []
    /// Mailbox id lists passed to `mailboxesConversations`, in order.
    private(set) var mailboxesCalls: [[Int64]] = []
    /// Action id lists passed to `undoAll`, in order.
    private(set) var undoAllCalls: [[Int64]] = []
    /// What `undo` and `undoAll` throw, if set.
    private var undoError: Error?
    /// Saved drafts by id.
    private var savedDrafts: [Int64: (draft: DraftInfo, updatedAt: Int64)] = [:]
    /// The drafts without an account, by id.
    private var leftDraftsByID: [Int64: DraftInfo] = [:]
    /// The saved drafts opened since `removeAccount` was called.
    private var openedDrafts: Set<Int64> = []
    /// The error `keepLeftDraft` throws, if set.
    private var keepError: Error?
    /// Every state of the user's messages there was, while they are noted (`noteStates`).
    private var states: [StoredState]?
    /// The next draft id.
    private var nextDraftID: Int64 = 500
    /// Forward links set with `setDraftForwardOf`, by draft id.
    private var forwardLinks: [Int64: UInt64] = [:]
    /// What `setDraftForwardOf` throws, when set (`failForwardLink(with:)`).
    private var forwardLinkError: Error?
    /// The error `saveDraft` throws, if set.
    private var saveError: Error?
    /// A clock for draft timestamps, advanced on every save.
    private var draftClock: Int64 = 1_700_000_000
    /// How long `saveDraft` blocks (to test the quit bound).
    var saveDelay: TimeInterval = 0
    /// How long `saveDraft` blocks after it stored the draft, before it
    /// returns the id.
    var saveReturnDelay: TimeInterval = 0
    /// The reads that fail (`failReads`).
    private var unreadable: Set<String> = []
    /// What they throw.
    private var readError: Error?
    /// The error `draftIsCancelledMessage` throws, if set.
    var cancelledLookupError: Error?
    /// How long `replyDraft` blocks.
    var replyDraftDelay: TimeInterval = 0
    /// How long `drafts` blocks after it read the list, before it returns it.
    var draftsReturnDelay: TimeInterval = 0
    /// How long `threadOutgoing` blocks (a conversation stays loading).
    var threadOutgoingDelay: TimeInterval = 0
    /// Runs in `threadMessages` before it answers, outside the lock: it may wait or throw.
    var threadMessagesHook: (@Sendable () throws -> Void)?
    /// Runs in `savedSearches` before it answers, outside the lock: the
    /// app reads them while it starts, after its mailboxes.
    var savedSearchesHook: (@Sendable () -> Void)?
    /// Runs in `createMailbox` before the folder is made, outside the lock.
    var createMailboxHook: (@Sendable () -> Void)?
    /// Runs in `archiveThread` before the conversation is moved, outside the lock.
    var archiveThreadHook: (@Sendable () -> Void)?
    /// Runs in `snoozeThread` before the conversation is snoozed, outside the lock.
    var snoozeThreadHook: (@Sendable () -> Void)?
    /// The error `snoozeThread` and `unsnoozeThread` throw, if set.
    var snoozeError: Error?
    /// The error `addSenderAddress` throws, if set.
    var addSenderAddressError: Error?
    /// Runs in `undoAll` before anything is taken back, outside the lock.
    var undoAllHook: (@Sendable () -> Void)?
    /// Runs in `moveThreadTo` once the conversation is moved, outside the lock.
    var moveThreadHook: (@Sendable () -> Void)?
    /// Runs in `messageRow` once the row is read, outside the lock.
    var messageRowHook: (@Sendable () -> Void)?
    /// The error `messageRow` throws, if set.
    var messageRowError: Error?
    /// Run before `messageRow` reads the store.
    var beforeMessageRowHook: (@Sendable () -> Void)?
    /// The error `outgoingToDraft` throws, if set.
    var takeBackError: Error?
    /// Runs in `threadOutgoing` before it answers, outside the lock.
    var threadOutgoingHook: (@Sendable () -> Void)?
    /// Runs in `replyDraft` with the message once the draft is made, outside the lock.
    var replyDraftHook: (@Sendable (UInt64) -> Void)?
    /// Runs in `suggestRecipients` before it answers, outside the lock.
    var suggestHook: (@Sendable () -> Void)?
    /// Runs in `templateFileData` before it answers.
    var templateFileHook: (@Sendable () -> Void)?
    /// Runs in `renderMessage` with the message, outside the lock.
    var renderHook: (@Sendable (UInt64) -> Void)?
    /// Runs at the start of `attachment`, outside the lock, so that a test can hold one back.
    var attachmentHook: (@Sendable () -> Void)?
    /// How long `drafts` blocks.
    var draftsDelay: TimeInterval = 0
    /// The one draft `cancelledLookupError` is thrown for; `nil` for every draft.
    var cancelledLookupFailsOnly: Int64?
    /// How long `send` blocks before it queues.
    var sendDelay: TimeInterval = 0
    /// How long `loadDraft` blocks after it has read the draft.
    var loadDelay: TimeInterval = 0
    /// The drafts that came out of the Outbox, as they came out.
    private var cancelledDrafts: [Int64: DraftInfo] = [:]
    /// The error `deleteDraft` throws, if set.
    private var deleteError: Error?
    /// The error `mailboxConversations` throws, if set.
    private var listError: Error?
    /// The error `checkLogin` throws, if set.
    private var loginError: Error?
    /// The error `addAccount` throws, if set.
    private var addAccountError: Error?
    /// The installed observer.
    private(set) var observer: CoreObserver?
    /// Whether Google sign-in is configured.
    private var googleAvailable: Bool = false
    /// The domains whose mail `mailHostedByGoogle` says is Google's.
    private var googleDomains: Set<String> = []
    /// The addresses `mailHostedByGoogle` was asked about.
    private var hostingLookups: [String] = []
    /// Scripted Google sign-in results, in order.
    private var signInResults: [Result<String, Error>] = []
    /// Seconds a Google sign-in blocks.
    private var signInDelay: TimeInterval = 0
    /// Login hints received by `signInWithGoogle`.
    private(set) var signInHints: [String] = []
    /// Whether Microsoft sign-in is configured.
    private var microsoftAvailable: Bool = false
    /// Scripted Microsoft sign-in results, in order.
    private var microsoftResults: [Result<String, Error>] = []
    /// Seconds a Microsoft sign-in blocks.
    private var microsoftDelay: TimeInterval = 0
    /// Login hints received by `signInWithMicrosoft`.
    private(set) var microsoftHints: [String] = []
    /// Refresh tokens the fake provider replaced, by the token that was used.
    private var rotations: [String: String] = [:]
    /// Servers received by `checkLogin`, in order.
    private(set) var checkedServers: [ServerInfo] = []
    /// User names received by `checkLogin`, in order.
    private(set) var checkedUsernames: [String] = []
    /// User names received by `addAccount`, in order.
    private(set) var addedUsernames: [String] = []
    /// Servers received by `addAccount`, in order.
    private(set) var addedServers: [ServerInfo] = []
    /// Sign-in methods received by `checkLogin`.
    private(set) var checkedAuth: [AuthMethod] = []
    /// The URL the fake sign-in opens.
    static let signInURL: String = "https://accounts.google.com/o/oauth2/v2/auth?client_id=fake&login_hint=x"
    /// The URL the fake Microsoft sign-in opens.
    static let microsoftSignInURL: String =
        "https://login.microsoftonline.com/common/oauth2/v2.0/authorize?client_id=fake&login_hint=x"
    /// Accounts with a running push.
    private(set) var pushing: Set<Int64> = []
    /// Accounts passed to `refreshPush`, in order.
    private(set) var refreshedPushes: [Int64] = []
    /// Passwords received by `checkLogin` and `startPush`, to prove they were passed through.
    private(set) var receivedPasswords: [String] = []
    /// Outbox ids passed to `cancelSend`.
    private(set) var cancelledSends: [Int64] = []
    /// Remote content of messages, by id (none when absent).
    private var remoteByID: [UInt64: (images: UInt32, trackers: UInt32, sender: String)] = [:]
    /// Sender trust per message; without an entry `.verified`, or `.noSender` without a sender.
    private var senderTrustByID: [UInt64: SenderTrust] = [:]
    /// Messages no sender's rule applies to, as encrypted mail (rendered with `onlyOnRequest`).
    private var onlyOnRequestIDs: Set<UInt64> = []
    /// Messages whose HTML declares no dark support (rendered with `needsLightPaper`).
    private var lightPaperIDs: Set<UInt64> = []
    /// Senders whose remote content always loads.
    private var alwaysSenders: Set<String> = []
    /// One `searchSorted` call's query, order and time zone.
    struct SearchOrder: Equatable {
        /// The query.
        let query: String
        /// The order asked for.
        let sort: SearchSort
        /// The time-zone offset passed.
        let utcOffsetSeconds: Int32
    }

    /// `searchSorted` calls, in order; read under `lock` through `searchOrderLog`.
    private var searchOrders: [SearchOrder] = []

    /// The `searchSorted` calls so far.
    var searchOrderLog: [SearchOrder] {
        locked { searchOrders }
    }

    /// `renderMessage` calls, in order.
    private(set) var renderRequests: [(id: UInt64, allowRemote: Bool)] = []
    /// `setRemoteSender` calls, in order.
    private(set) var remoteSenderCalls: [(address: String, always: Bool)] = []
    /// `setAccountLabel` calls, in order.
    private(set) var labelUpdates: [(id: Int64, label: String)] = []
    /// `updateAccount` calls, in order.
    private(set) var accountUpdates: [(id: Int64, displayName: String, signature: String)] = []
    /// `setSignatureOptions` calls, in order.
    private(set) var signatureOptionUpdates: [(id: Int64, options: SignatureChoices)] = []
    /// Accounts removed with `removeAccount`, in order.
    private(set) var removedAccounts: [Int64] = []
    /// Accounts `removeAccount` is removing: their syncs and deliveries fail
    /// with `NotFound`, as the bridge's do.
    private var removingAccounts: Set<Int64> = []
    /// Holds `removeAccount` open (after it stopped the account's work) until `releaseRemoval`.
    private var removalGate: DispatchSemaphore?
    /// Where a call can be held (`hold`).
    enum HoldPoint {
        /// It has not done anything.
        case before
        /// It is done, and the caller has not heard.
        case after
    }
    /// A call to hold.
    private struct HeldCall {
        /// The method.
        let call: String
        /// Where it stops.
        let point: HoldPoint
        /// What it waits at.
        let gate: DispatchSemaphore = DispatchSemaphore(value: 0)
        /// Whether it got there.
        var isThere: Bool = false
    }
    /// The call to hold, if any (`hold`).
    private var heldCall: HeldCall?
    /// The error `setRemoteSender` throws, if set.
    private var remoteSenderError: Error?
    /// The error `searchSorted` throws, if set.
    private var searchError: Error?
    /// The blocked senders, lower-cased.
    private var blockedSenderSet: [String] = []
    /// The error `blockedSenders` and `setSenderBlocked` throw, if set.
    private var blockedSenderError: Error?
    /// Snoozed conversations: thread id to the time they return.
    private var snoozes: [Int64: Int64] = [:]
    /// Returned conversations still marked: thread id to the time they came back.
    private var returnedThreads: [Int64: Int64] = [:]
    /// The time `returnDueSnoozes` reads (Unix seconds).
    private var snoozeClock: Int64 = 0
    /// The times `sendScheduled` was called with.
    private var scheduledSends: [Int64] = []
    /// What each message offers for leaving its list.
    private var unsubscribeOffers: [UInt64: UnsubscribeOffer] = [:]
    /// The senders an unsubscribe request was sent to, lower-cased.
    private var unsubscribeRequested: Set<String> = []
    /// The error `unsubscribeOneClick` and `unsubscribeEmail` throw, if set.
    private var unsubscribeError: Error?
    /// The undo-send delays `unsubscribeEmail` was called with.
    private var unsubscribeEmailDelays: [UInt32] = []
    /// A gate holding `unsubscribeOneClick` open, if set.
    private var unsubscribeGate: DispatchSemaphore?
    /// Each message's invitation card.
    private var inviteCards: [UInt64: RimuUI.InviteCard] = [:]
    /// Each message's invitation file.
    private var inviteFiles: [UInt64: Data] = [:]
    /// The error `answerInvite` throws, if set.
    private var inviteError: Error?
    /// The answer `answerInvite` reports as replaced, if any.
    private var invitePrevious: RimuUI.StoredInviteAnswer?
    /// The organizer `answerInvite` reports.
    private var inviteOrganizer: String = "Anna Petrova"
    /// The calls to `answerInvite`, in order.
    private var inviteAnswerLog: [(messageID: UInt64, answer: RimuUI.InviteAnswer, undoSeconds: UInt32)] = []
    /// The calls to `undoInviteAnswer` that worked, in order.
    private var inviteRestoreLog: [(messageID: UInt64, previous: RimuUI.StoredInviteAnswer?)] = []
    /// The error `undoInviteAnswer` throws, if set.
    private var inviteUndoError: Error?
    /// The error `forwardDraft` throws, if set.
    private var forwardError: Error?
    /// The error `removeAccount` throws, if set.
    private var removeError: Error?
    /// The error `updateAccount` throws, if set.
    private var updateError: Error?
    /// Markdown received by `previewMarkdown`, in order.
    private(set) var previewedMarkdown: [String] = []
    /// The HTML and forwarded message received by `renderQuoted`, in order.
    private(set) var renderedQuoted: [(html: String, forwardOf: UInt64?)] = []
    /// Inline images of messages' HTML bodies, which a forward's quoted original references.
    private var forwardInlineImages: [UInt64: [DraftFile]] = [:]
    /// Whether quoted originals are light-only HTML (`needsLightPaper` of
    /// `renderQuoted` and `quotedNeedsLightPaper` of `outgoingMessage`).
    private var quotedNeedsLightPaper: Bool = false
    /// The delay of each `renderQuoted`, in seconds.
    private var renderQuotedDelay: TimeInterval = 0
    /// Whether `replyDraft` gives the original apart from the text, as the
    /// core does (`setRepliesCarryOriginal`).
    private var repliesCarryOriginal: Bool = false

    /// Every message the system search feed knows, newest first.
    private var systemSearchMessages: [SystemSearchMessage] = []
    /// The ids the system search index took in.
    private var systemSearchListedIDs: Set<UInt64> = []
    /// The ids the system search index must drop.
    private var systemSearchRemovedIDs: [UInt64] = []
    /// The system search token.
    private var systemSearchTokenValue: String?
    /// The undo-send delay of each `send`, in order.
    private var sentUndoSecondsLog: [UInt32] = []
    /// The error the next `systemSearchBatch` throws (once).
    private var systemSearchBatchError: Error?

    /// Bridge calls made on the main thread (should stay zero).
    private(set) var mainThreadCalls: Int = 0
    /// Names of the calls made, in order; guarded by `lock`.
    private var callLog: [String] = []
    /// Names of the calls made, in order. Read under the lock, because
    /// background work may still be recording calls while a test looks.
    var calls: [String] {
        lock.lock()
        defer { lock.unlock() }
        return callLog
    }
    /// Passwords received by `sync`, by account id (tests check the lookup path).
    private(set) var syncPasswords: [Int64: String] = [:]

    // MARK: Setup

    /// Add an account.
    ///
    /// - Parameters:
    ///   - id: Account id.
    ///   - email: Address.
    ///   - canSync: Whether it has a server.
    ///   - displayName: The display name.
    ///   - signature: The signature in Markdown.
    ///   - auth: How it signs in.
    ///   - usesLabels: Whether its folders are Gmail labels.
    ///   - username: The login name (the address by default).
    ///   - signatureOptions: Its signature choices (by default every kind of
    ///     mail is signed, right after the text).
    func addAccount(
        id: Int64, email: String, canSync: Bool = true, displayName: String = "", signature: String = "",
        auth: AuthMethod = .password, usesLabels: Bool = false, username: String? = nil,
        signatureOptions: SignatureChoices = SignatureChoices(onNew: true, onReplies: true, onForwards: true, position: .afterText)
    ) {
        locked {
            accountList.append(
                AccountInfo(
                    id: id, email: email, username: username ?? email, displayName: displayName, signature: signature,
                    signatureOnNew: signatureOptions.onNew, signatureOnReplies: signatureOptions.onReplies,
                    signatureOnForwards: signatureOptions.onForwards, signatureAtEnd: signatureOptions.position == .atEnd,
                    canSync: canSync, auth: auth, usesLabels: usesLabels, addresses: []))
        }
    }

    /// Add a mailbox.
    ///
    /// - Parameters:
    ///   - id: Mailbox id.
    ///   - accountID: Owning account.
    ///   - name: Server name.
    ///   - kind: Special purpose.
    ///   - delimiter: Its server's hierarchy delimiter, if it reports one.
    func addMailbox(id: Int64, accountID: Int64, name: String, kind: MailboxKind, delimiter: String? = nil) {
        locked {
            mailboxList[accountID, default: []]
                .append(
                    MailboxInfo(
                        id: id, accountId: accountID, name: name, kind: kind, total: 0, unread: 0, delimiter: delimiter))
            contents[id] = []
        }
    }

    /// Remove a mailbox and its copies, as a sync does when the folder was
    /// deleted elsewhere (the app is not told; its next sidebar load sees it).
    ///
    /// - Parameter id: The mailbox.
    func removeMailbox(id: Int64) {
        locked {
            for account in Array(mailboxList.keys) {
                mailboxList[account]?.removeAll { $0.id == id }
            }
            contents[id] = nil
        }
    }

    /// Add messages to a mailbox (appended, so newest first means add newest first).
    ///
    /// - Parameters:
    ///   - ids: Message ids.
    ///   - mailboxID: The mailbox.
    ///   - read: Whether they start read.
    func addMessages(_ ids: [UInt64], to mailboxID: Int64, read: Bool = false) {
        locked {
            for id in ids {
                messagesByID[id] = Self.row(id: id, read: read)
                contents[mailboxID, default: []].append(id)
            }
        }
    }

    /// Give a message another copy.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - mailboxID: The mailbox it is in too.
    func addCopy(of id: UInt64, in mailboxID: Int64) {
        locked { contents[mailboxID, default: []].append(id) }
    }

    /// Make a message the one its conversation's row stands for in a mailbox, as the newest is.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - mailboxID: The mailbox; the message leaves any other.
    func putFirst(_ id: UInt64, in mailboxID: Int64) {
        locked {
            for key in contents.keys {
                contents[key]?.removeAll { $0 == id }
            }
            contents[mailboxID, default: []].insert(id, at: 0)
        }
    }

    /// Give a message remote content: images that can load, trackers the core strips, and its sender.
    ///
    /// - Parameters:
    ///   - images: Remote images.
    ///   - trackers: Trackers.
    ///   - sender: The sender's lower-cased address ("" when unknown).
    ///   - id: The message.
    func setRemote(images: UInt32, trackers: UInt32, sender: String, for id: UInt64) {
        locked { remoteByID[id] = (images, trackers, sender) }
    }

    /// Set whether "Always for this sender" can apply to a message's rendering.
    ///
    /// - Parameters:
    ///   - trust: The sender trust the rendering reports.
    ///   - id: The message.
    func setSenderTrust(_ trust: SenderTrust, for id: UInt64) {
        locked { senderTrustByID[id] = trust }
    }

    /// Mark a message as encrypted mail: no sender's rule loads its remote content.
    ///
    /// - Parameter id: The message.
    func setOnlyOnRequest(_ id: UInt64) {
        locked { _ = onlyOnRequestIDs.insert(id) }
    }

    /// Mark a message as light-only HTML: its rendering then has `needsLightPaper` set.
    ///
    /// - Parameter id: The message.
    func setNeedsLightPaper(for id: UInt64) {
        locked { _ = lightPaperIDs.insert(id) }
    }

    /// Say which messages have no copy the server confirmed: a search hit
    /// or a single row of one names no mailbox, as in the core.
    ///
    /// - Parameter ids: The messages; every other one is confirmed.
    func setUnconfirmed(_ ids: Set<UInt64>) {
        locked { unconfirmedIDs = ids }
    }

    /// Make a query return these message ids.
    ///
    /// - Parameters:
    ///   - query: The exact query.
    ///   - ids: The hits, best first.
    ///   - scope: Where it finds them; `nil` for wherever they are, also when they are in no mailbox.
    func setSearchHits(_ query: String, _ ids: [UInt64], in scope: FakeSearchScope? = nil) {
        locked {
            searchHits[query] = ids
            searchScopes[query] = scope
        }
    }

    /// The hits of a query that it finds where they are now. Caller holds the lock.
    ///
    /// - Parameters:
    ///   - query: The query.
    ///   - sort: The order: by date, hits found by meaning alone are left out when any other is found.
    ///   - assumed: Flags some messages are taken to have instead of their own.
    /// - Returns: Their ids, best first.
    private func currentHits(_ query: String, sort: SearchSort, assuming assumed: [AssumedFlags] = []) -> [UInt64] {
        let ids: [UInt64] = placedHits(query, assuming: assumed)
        switch sort {
        case .relevance:
            return ids
        case .newestFirst, .oldestFirst:
            let meaningOnly: Set<UInt64> = meaningOnlyHits[query] ?? []
            let byWord: [UInt64] = ids.filter { !meaningOnly.contains($0) }
            return byWord.isEmpty ? ids : byWord
        }
    }

    /// The hits of a query, whatever the order, that it finds where they are now. Caller holds the lock.
    ///
    /// - Parameters:
    ///   - query: The query.
    ///   - assumed: Flags some messages are taken to have instead of their own.
    /// - Returns: Their ids, best first.
    private func placedHits(_ query: String, assuming assumed: [AssumedFlags]) -> [UInt64] {
        let ids: [UInt64] = searchHits[query] ?? []
        guard let scope = searchScopes[query] else {
            return ids
        }
        let mailboxes: [MailboxInfo] = mailboxList.values.flatMap { $0 }
        return ids.filter { id in
            messagesByID[id].map { stored in
                var message: MessageRow = stored
                for flags in assumed where flags.messageId == id {
                    message.isRead = flags.read ?? message.isRead
                    message.isStarred = flags.starred ?? message.isStarred
                }
                return scope.finds(
                    message, in: mailboxes.filter { contents[$0.id]?.contains(id) == true }, movedTo: pendingMoves[id])
            } ?? false
        }
    }

    /// Make a query report some hits as found by meaning alone and some
    /// corrected words, as the core does.
    ///
    /// - Parameters:
    ///   - query: The exact query.
    ///   - meaningOnly: The hits found by meaning alone.
    ///   - corrections: The (typed, used) pairs, in query order.
    func setSearchDetails(_ query: String, meaningOnly: Set<UInt64> = [], corrections: [SearchCorrection] = []) {
        locked {
            meaningOnlyHits[query] = meaningOnly
            searchCorrections[query] = corrections
        }
    }

    /// Set the document `renderMessage` returns for a message (else "<p>Body N</p>").
    ///
    /// - Parameters:
    ///   - document: The rendered document.
    ///   - id: The message.
    func setDocument(_ document: String, for id: UInt64) {
        locked { documentsByID[id] = document }
    }

    /// Set the header details `messageDetails` returns for a message.
    ///
    /// - Parameters:
    ///   - details: The details.
    ///   - id: The message.
    func setDetails(_ details: MessageDetailsInfo, for id: UInt64) {
        locked { detailsByID[id] = details }
    }

    /// Set a message's attachment files (their positions match the details).
    ///
    /// - Parameters:
    ///   - files: The files.
    ///   - id: The message.
    func setAttachments(_ files: [AttachmentFile], for id: UInt64) {
        locked { attachmentFiles[id] = files }
    }

    /// Set the people `suggestRecipients` searches, best first.
    ///
    /// - Parameter people: The address book.
    func setAddressBook(_ people: [Person]) {
        locked { addressBook = people }
    }

    /// Set what `contactDetails` says about an address.
    ///
    /// - Parameters:
    ///   - details: The details.
    ///   - email: The address, lower-cased.
    func setContact(_ details: ContactDetails, for email: String) {
        locked { contacts[email] = details }
    }

    /// Make `setRemoteSender` throw.
    ///
    /// - Parameter error: The error, or `nil` to succeed again.
    func failRemoteSender(with error: Error?) {
        locked { remoteSenderError = error }
    }

    /// Make `searchSorted` throw.
    ///
    /// - Parameter error: The error, or `nil` to succeed again.
    func failSearch(with error: Error?) {
        locked { searchError = error }
    }

    /// Set the time `returnDueSnoozes` reads.
    ///
    /// - Parameter now: Unix seconds.
    func setSnoozeClock(_ now: Int64) {
        locked { snoozeClock = now }
    }

    /// The snoozed conversations with their times.
    var snoozedThreads: [Int64: Int64] {
        locked { snoozes }
    }

    /// The returned conversations still marked.
    var returnedMarks: [Int64: Int64] {
        locked { returnedThreads }
    }

    /// The times `sendScheduled` was called with.
    var scheduledTimes: [Int64] {
        locked { scheduledSends }
    }

    /// Give a message an unsubscribe offer.
    ///
    /// - Parameters:
    ///   - offer: The offer, or `nil` for none.
    ///   - id: The message.
    func setUnsubscribeOffer(_ offer: UnsubscribeOffer?, for id: UInt64) {
        locked { unsubscribeOffers[id] = offer }
    }

    /// Make `unsubscribeOneClick` and `unsubscribeEmail` throw.
    ///
    /// - Parameter error: The error, or `nil` to succeed again.
    func failUnsubscribe(with error: Error?) {
        locked { unsubscribeError = error }
    }

    /// Hold the next `unsubscribeOneClick` open until `releaseUnsubscribe`.
    func holdUnsubscribe() {
        locked { unsubscribeGate = DispatchSemaphore(value: 0) }
    }

    /// Let a held `unsubscribeOneClick` finish.
    func releaseUnsubscribe() {
        let gate: DispatchSemaphore? = locked {
            defer { unsubscribeGate = nil }
            return unsubscribeGate
        }
        gate?.signal()
    }

    /// The senders an unsubscribe request was sent to, A to Z.
    var unsubscribeRequestedList: [String] {
        locked { unsubscribeRequested.sorted() }
    }

    /// The undo-send delays `unsubscribeEmail` was called with.
    var unsubscribeDelays: [UInt32] {
        locked { unsubscribeEmailDelays }
    }

    /// Set (or clear) a message's invitation card.
    ///
    /// - Parameters:
    ///   - card: The card, or `nil` for none.
    ///   - id: The message.
    func setInviteCard(_ card: RimuUI.InviteCard?, for id: UInt64) {
        locked { inviteCards[id] = card }
    }

    /// Set (or clear) a message's invitation file.
    ///
    /// - Parameters:
    ///   - data: The iCalendar bytes, or `nil` for none.
    ///   - id: The message.
    func setInviteICS(_ data: Data?, for id: UInt64) {
        locked { inviteFiles[id] = data }
    }

    /// Make `answerInvite` throw.
    ///
    /// - Parameter error: The error, or `nil` to succeed again.
    func failInviteAnswer(with error: Error?) {
        locked { inviteError = error }
    }

    /// What `answerInvite` reports: the organizer and the answer it replaced.
    ///
    /// - Parameters:
    ///   - organizer: The organizer's name.
    ///   - previous: The answer stored before, if any.
    func setInviteReply(organizer: String, previous: RimuUI.StoredInviteAnswer?) {
        locked {
            inviteOrganizer = organizer
            invitePrevious = previous
        }
    }

    /// The calls to `answerInvite`, in order.
    var inviteAnswers: [(messageID: UInt64, answer: RimuUI.InviteAnswer, undoSeconds: UInt32)] {
        locked { inviteAnswerLog }
    }

    /// The calls to `undoInviteAnswer` that worked, in order.
    var inviteRestores: [(messageID: UInt64, previous: RimuUI.StoredInviteAnswer?)] {
        locked { inviteRestoreLog }
    }

    /// Make `blockedSenders` and `setSenderBlocked` throw.
    ///
    /// - Parameter error: The error, or `nil` to succeed again.
    func failBlockedSenders(with error: Error?) {
        locked { blockedSenderError = error }
    }

    /// The blocked senders, A to Z.
    var blockedSenderList: [String] {
        locked { blockedSenderSet.sorted() }
    }

    /// Make `mailboxConversations` throw.
    ///
    /// - Parameter error: The error, or `nil` to succeed again.
    func failList(with error: Error?) {
        locked { listError = error }
    }

    /// Make `forwardDraft` throw.
    ///
    /// - Parameter error: The error, or `nil` to succeed again.
    func failForward(with error: Error?) {
        locked { forwardError = error }
    }

    /// Give a message's HTML body an inline image: its forward's quoted
    /// HTML then references it and the forward draft carries the file.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - cid: The image's content id.
    ///   - filename: Its file name.
    func addForwardInlineImage(messageID: UInt64, cid: String, filename: String = "inline.png") {
        locked {
            forwardInlineImages[messageID, default: []].append(
                DraftFile(filename: filename, mime: "image/png", data: Data([1, 2, 3]), inlineCid: cid))
        }
    }

    /// Mark quoted originals as light-only HTML (or not).
    ///
    /// - Parameter needed: Whether they need the light paper card.
    func setQuotedNeedsLightPaper(_ needed: Bool) {
        locked { quotedNeedsLightPaper = needed }
    }

    /// Make `replyDraft` give the original apart from the text, as the core
    /// does: two empty lines of Markdown and the original in `quoted`
    /// (`FakeMailService.replyOriginal(of:)`). Off, a reply quotes in its
    /// Markdown, as a draft saved by an earlier version does.
    ///
    /// - Parameter carried: Whether replies carry their original.
    func setRepliesCarryOriginal(_ carried: Bool) {
        locked { repliesCarryOriginal = carried }
    }

    /// The original a reply carries when `setRepliesCarryOriginal` is on.
    ///
    /// - Parameter messageID: The message answered.
    /// - Returns: The line saying who wrote it, then the message in a quote.
    static func replyOriginal(of messageID: UInt64) -> QuotedOriginal {
        QuotedOriginal(
            html: "<div>Sender \(messageID) wrote:</div><br>\n<!--rimu-original-->\n"
                + "<blockquote type=\"cite\">\n<p>quoted \(messageID)</p>\n</blockquote>",
            text: "Sender \(messageID) wrote:\n\n> quoted \(messageID)")
    }

    /// Make `renderQuoted` slow.
    ///
    /// - Parameter seconds: The delay of each call.
    func setRenderQuotedDelay(_ seconds: TimeInterval) {
        locked { renderQuotedDelay = seconds }
    }

    /// The `cid:` reference the core writes for a content id: every byte
    /// outside `A-Za-z0-9-._~` percent-encoded.
    ///
    /// - Parameter cid: The content id.
    /// - Returns: `cid:` and the encoded id.
    static func cidReference(_ cid: String) -> String {
        let unreserved: CharacterSet = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return "cid:" + (cid.addingPercentEncoding(withAllowedCharacters: unreserved) ?? cid)
    }

    /// Make `removeAccount` throw.
    ///
    /// - Parameter error: The error, or `nil` to succeed again.
    func failRemove(with error: Error?) {
        locked { removeError = error }
    }

    /// Hold the next `removeAccount` open, after it stopped the account's
    /// work and before it deletes anything, until `releaseRemoval`.
    func holdRemoval() {
        locked { removalGate = DispatchSemaphore(value: 0) }
    }

    /// Let a held `removeAccount` go on.
    func releaseRemoval() {
        let gate: DispatchSemaphore? = locked {
            defer { removalGate = nil }
            return removalGate
        }
        gate?.signal()
    }

    /// Hold the next call of a method at a point until `letGo`: `saveDraft`,
    /// `send`, `sendScheduled`, `outgoingToDraft`, `cancelSend`, `loadDraft`,
    /// `waitingOutbox`, `drafts`, `removeAccount`, or, before only, `addSenderAddress`,
    /// `updateAccount`, `setAccountLabel` or `setSignatureOptions`.
    ///
    /// - Parameters:
    ///   - call: The method.
    ///   - point: Where it stops.
    func hold(_ call: String, _ point: HoldPoint) {
        locked { heldCall = HeldCall(call: call, point: point) }
    }

    /// Whether the call to hold (`hold`) got to its point.
    var isHolding: Bool {
        locked { heldCall?.isThere == true }
    }

    /// Let the held call go on; without one, no call is held any more.
    func letGo() {
        let gate: DispatchSemaphore? = locked {
            defer { heldCall = nil }
            return heldCall?.gate
        }
        gate?.signal()
    }

    /// Wait here if this call is to be held at this point.
    ///
    /// - Parameters:
    ///   - call: The method.
    ///   - point: The point it got to.
    private func pass(_ call: String, _ point: HoldPoint) {
        let gate: DispatchSemaphore? = locked {
            guard let held = heldCall, held.call == call, held.point == point, !held.isThere else {
                return nil
            }
            heldCall?.isThere = true
            return held.gate
        }
        gate?.wait()
    }

    /// Refuse to write for an account that was removed, as the core does.
    ///
    /// - Parameter accountID: The account.
    private func refuseRemoved(_ accountID: Int64) throws {
        if accountID == 0 || removedAccounts.contains(accountID) {
            throw RimuError.NotFound(message: "no account \(accountID)")
        }
    }

    /// Whether `removeAccount` is under way for an account.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: `true` while it runs.
    func isRemoving(_ accountID: Int64) -> Bool {
        locked { removingAccounts.contains(accountID) }
    }

    /// Make `updateAccount` throw.
    ///
    /// - Parameter error: The error, or `nil` to succeed again.
    func failUpdate(with error: Error?) {
        locked { updateError = error }
    }

    /// Make `send` throw.
    ///
    /// - Parameter error: The error, or `nil` to succeed again.
    func failSend(with error: Error?) {
        locked { sendError = error }
    }

    /// Make `sync` throw for an account.
    ///
    /// - Parameters:
    ///   - error: The error.
    ///   - accountID: The account.
    func failSync(with error: Error, for accountID: Int64) {
        locked { syncErrors[accountID] = error }
    }

    /// The accounts synced so far, one entry per `sync`, in order.
    var syncedAccounts: [Int64] {
        locked { syncLog }
    }

    /// Change whether an account has a server.
    ///
    /// - Parameters:
    ///   - canSync: Whether it has one.
    ///   - accountID: The account.
    func setCanSync(_ canSync: Bool, for accountID: Int64) {
        locked {
            for index in accountList.indices where accountList[index].id == accountID {
                accountList[index].canSync = canSync
            }
        }
    }

    /// The current state of a message.
    ///
    /// - Parameter id: The message.
    /// - Returns: Its row, if it exists.
    func message(_ id: UInt64) -> MessageRow? {
        locked { messagesByID[id] }
    }

    /// The message ids in a mailbox.
    ///
    /// - Parameter mailboxID: The mailbox.
    /// - Returns: The ids, in order.
    func ids(in mailboxID: Int64) -> [UInt64] {
        locked { contents[mailboxID] ?? [] }
    }

    /// A test row.
    ///
    /// - Parameters:
    ///   - id: Message id.
    ///   - read: Read state.
    /// - Returns: The row.
    static func row(id: UInt64, read: Bool) -> MessageRow {
        MessageRow(
            id: id,
            threadId: Int64(id),
            date: 1_700_000_000 - Int64(id),
            subject: "Subject \(id)",
            fromName: "Sender \(id)",
            fromEmail: "sender\(id)@example.com",
            preview: "Preview \(id)",
            hasAttachments: false,
            isRead: read,
            isStarred: false,
            snippet: [],
            mailboxId: nil,
            threadCount: 1,
            meaningOnly: false
        )
    }

    // MARK: MailService

    /// See `MailService.accounts()`.
    ///
    /// - Returns: The accounts.
    func accounts() throws -> [AccountInfo] {
        try refuseRead("accounts")
        return record("accounts") {
            accountList.map { account in
                var filled: AccountInfo = account
                filled.addresses = senderAddresses(of: account)
                return filled
            }
        }
    }

    /// An account's sender addresses: its own first, then aliases; one default. Caller holds the lock.
    ///
    /// - Parameter account: The account.
    /// - Returns: The addresses.
    private func senderAddresses(of account: AccountInfo) -> [SenderAddressInfo] {
        let main: SenderAddressInfo = SenderAddressInfo(
            email: account.email, displayName: account.displayName, isMain: true, isDefault: false)
        let all: [SenderAddressInfo] = [main] + (aliases[account.id] ?? [])
        let chosen: String = defaultSenders[account.id] ?? account.email
        return all.map { address in
            var marked: SenderAddressInfo = address
            marked.isDefault = SenderAddresses.same(address.email, chosen)
            return marked
        }
    }

    /// See `MailService.addSenderAddress(accountId:email:displayName:)`.
    ///
    /// - Returns: `false` for the account's own address.
    func addSenderAddress(accountId: Int64, email: String, displayName: String) throws -> Bool {
        pass("addSenderAddress", .before)
        return try recordThrowing("addSenderAddress") {
            if let addSenderAddressError {
                throw addSenderAddressError
            }
            guard let account = accountList.first(where: { $0.id == accountId }),
                !SenderAddresses.same(account.email, email)
            else {
                return false
            }
            var list: [SenderAddressInfo] = aliases[accountId] ?? []
            let alias: SenderAddressInfo = SenderAddressInfo(email: email, displayName: displayName, isMain: false, isDefault: false)
            if let index = list.firstIndex(where: { SenderAddresses.same($0.email, email) }) {
                list[index] = alias
            } else {
                list.append(alias)
            }
            aliases[accountId] = list
            return true
        }
    }

    /// See `MailService.removeSenderAddress(accountId:email:)`.
    ///
    /// - Returns: The alias as it was; `nil` when there was none.
    func removeSenderAddress(accountId: Int64, email: String) throws -> SenderAddressInfo? {
        record("removeSenderAddress") {
            guard let index = aliases[accountId]?.firstIndex(where: { SenderAddresses.same($0.email, email) }),
                var removed = aliases[accountId]?.remove(at: index)
            else {
                return nil
            }
            if let chosen = defaultSenders[accountId], SenderAddresses.same(chosen, email) {
                defaultSenders[accountId] = nil
                removed.isDefault = true
            }
            return removed
        }
    }

    /// See `MailService.restoreSenderAddress(accountId:removed:)`. Fails with `addSenderAddressError`.
    func restoreSenderAddress(accountId: Int64, removed: SenderAddressInfo) throws {
        try recordThrowing("restoreSenderAddress") {
            if let addSenderAddressError {
                throw addSenderAddressError
            }
            guard aliases[accountId]?.contains(where: { SenderAddresses.same($0.email, removed.email) }) != true else {
                return
            }
            aliases[accountId, default: []].append(removed)
            if removed.isDefault, defaultSenders[accountId] == nil {
                defaultSenders[accountId] = removed.email
            }
        }
    }

    /// See `MailService.setDefaultSender(accountId:email:)`.
    func setDefaultSender(accountId: Int64, email: String) throws {
        record("setDefaultSender") { defaultSenders[accountId] = email }
    }

    /// See `MailService.setAccountLabel(accountId:label:)`. Fails like `updateAccount` after `failUpdate`.
    func setAccountLabel(accountId: Int64, label: String) throws {
        pass("setAccountLabel", .before)
        try recordThrowing("setAccountLabel") {
            if let updateError {
                throw updateError
            }
            guard let index = accountList.firstIndex(where: { $0.id == accountId }) else {
                throw RimuError.NotFound(message: "no account \(accountId)")
            }
            accountList[index].label = label
            labelUpdates.append((accountId, label))
        }
    }

    /// See `MailService.updateAccount(accountId:displayName:signature:)`.
    func updateAccount(accountId: Int64, displayName: String, signature: String) throws {
        pass("updateAccount", .before)
        try recordThrowing("updateAccount") {
            if let updateError {
                throw updateError
            }
            guard let index = accountList.firstIndex(where: { $0.id == accountId }) else {
                throw RimuError.NotFound(message: "no account \(accountId)")
            }
            accountList[index].displayName = displayName
            accountList[index].signature = signature
            accountUpdates.append((accountId, displayName, signature))
        }
    }

    /// See `MailService.setSignatureOptions(accountId:options:)`.
    func setSignatureOptions(accountId: Int64, options: SignatureChoices) throws {
        pass("setSignatureOptions", .before)
        try recordThrowing("setSignatureOptions") {
            if let updateError {
                throw updateError
            }
            guard let index = accountList.firstIndex(where: { $0.id == accountId }) else {
                throw RimuError.NotFound(message: "no account \(accountId)")
            }
            accountList[index].signatureOnNew = options.onNew
            accountList[index].signatureOnReplies = options.onReplies
            accountList[index].signatureOnForwards = options.onForwards
            accountList[index].signatureAtEnd = options.position == .atEnd
            signatureOptionUpdates.append((accountId, options))
        }
    }

    /// See `MailService.removeAccount(accountId:keptDrafts:deletedDrafts:)`.
    ///
    /// - Returns: The messages deleted (those in the account's mailboxes) and what stays without an account.
    func removeAccount(accountId: Int64, keptDrafts: [Int64], deletedDrafts: [Int64]) throws -> RemovedAccount {
        defer { pass("removeAccount", .after) }
        // As the core: what is saved or opened from here on stays.
        let seen: [Int64: Int64] = locked {
            openedDrafts = []
            return savedDrafts.mapValues(\.updatedAt)
        }
        // As the bridge: the account's held sync and delivery are let go and
        // fail with `NotFound`, and the removal waits for them first.
        let gate: DispatchSemaphore? = locked {
            removingAccounts.insert(accountId)
            syncGates.removeValue(forKey: accountId)?.signal()
            deliverGates.removeValue(forKey: accountId)?.signal()
            return removalGate
        }
        defer { locked { _ = removingAccounts.remove(accountId) } }
        while locked({ (syncsRunning[accountId] ?? 0) + (deliveriesRunning[accountId] ?? 0) > 0 }) {
            Thread.sleep(forTimeInterval: 0.001)
        }
        gate?.wait()
        return try recordThrowing("removeAccount") {
            if let removeError {
                throw removeError
            }
            guard accountList.contains(where: { $0.id == accountId }) else {
                throw RimuError.NotFound(message: "no account \(accountId)")
            }
            let boxes: [Int64] = (mailboxList[accountId] ?? []).map(\.id)
            let ids: [UInt64] = boxes.flatMap { contents[$0] ?? [] }
            for box in boxes {
                contents[box] = nil
            }
            for id in ids {
                messagesByID[id] = nil
            }
            mailboxList[accountId] = nil
            accountList.removeAll { $0.id == accountId }
            pushing.remove(accountId)
            ruleStore.removeAccount(accountId)
            removedAccounts.append(accountId)
            for id in deletedDrafts {
                leftDraftsByID[id] = nil
            }
            let own: [Int64: (draft: DraftInfo, updatedAt: Int64)] = savedDrafts.filter { $0.value.draft.accountId == accountId }
            var left: [Int64] = []
            for (id, saved) in own.sorted(by: { $0.key < $1.key }) {
                savedDrafts[id] = nil
                if !deletedDrafts.contains(id),
                    keptDrafts.contains(id) || openedDrafts.contains(id) || seen[id] != saved.updatedAt
                {
                    leave(saved.draft, as: id, forwardOf: forwardLinks[id])
                    left.append(id)
                }
                forwardLinks[id] = nil
            }
            return RemovedAccount(
                messages: UInt64(ids.count), drafts: left, unsent: takeUnsent(accountId),
                undelivered: takeUndelivered(accountId))
        }
    }

    /// Keep a draft without an account. Called with the lock held.
    ///
    /// - Parameters:
    ///   - draft: What it says.
    ///   - id: Its id.
    ///   - forwardOf: The message it forwards. Links to messages that are gone go.
    private func leave(_ draft: DraftInfo, as id: Int64, forwardOf: UInt64?) {
        var draft: DraftInfo = draft
        draft.accountId = 0
        draft.fromAddress = nil
        draft.inReplyTo = draft.inReplyTo.flatMap { messagesByID[$0] == nil ? nil : $0 }
        draft.forwardOf = forwardOf.flatMap { messagesByID[$0] == nil ? nil : $0 }
        leftDraftsByID[id] = draft
    }

    /// See `MailService.leftDrafts()`.
    ///
    /// - Returns: The drafts without an account, in the order they were made.
    func leftDrafts() throws -> [LeftDraft] {
        record("leftDrafts") {
            leftDraftsByID.sorted { $0.key < $1.key }.map { LeftDraft(draftId: $0.key, draft: $0.value) }
        }
    }

    /// See `MailService.keepLeftDraft(draftId:draft:)`.
    ///
    /// - Returns: The draft's id.
    func keepLeftDraft(draftId: Int64?, draft: DraftInfo) throws -> Int64 {
        try recordThrowing("keepLeftDraft") {
            if let keepError {
                throw keepError
            }
            if let draftId, leftDraftsByID[draftId] == nil {
                throw RimuError.NotFound(message: "no draft \(draftId)")
            }
            let id: Int64 = draftId ?? { nextDraftID += 1; return nextDraftID }()
            leave(draft, as: id, forwardOf: draft.forwardOf)
            return id
        }
    }

    /// Make `keepLeftDraft` throw (or succeed again with `nil`).
    ///
    /// - Parameter error: The error.
    func failKeep(with error: Error?) {
        locked { keepError = error }
    }

    /// Take the waiting messages of a removed account that were surely not
    /// sent out of the Outbox. Called with the lock held.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The messages.
    private func takeUnsent(_ accountID: Int64) -> [UnsentMessage] {
        let unsent: [UnsentMessage] = outboxEntries.map(\.entry).filter { entry in
            guard entry.accountId == accountID, entry.error?.hasPrefix("May have been delivered") != true else {
                return false
            }
            switch entry.status {
            case .queued, .failed: return true
            case .sending, .sent: return false
            }
        }.compactMap { entry in
            outboxDrafts[entry.id].map(Self.asAttached).map { draft in
                nextDraftID += 1
                leave(draft, as: nextDraftID, forwardOf: nil)
                return UnsentMessage(outboxId: entry.id, draftId: nextDraftID, draft: draft)
            }
        }
        outboxEntries.removeAll { entry in unsent.contains { $0.outboxId == entry.entry.id } }
        return unsent
    }

    /// Take what is left in the Outbox of a removed account (`takeUnsent`).
    /// Called with the lock held.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The messages the server may have.
    private func takeUndelivered(_ accountID: Int64) -> [UndeliveredMessage] {
        let left: [OutboxEntry] = outboxEntries.map(\.entry).filter { $0.accountId == accountID }
        outboxEntries.removeAll { $0.account == accountID }
        return left.filter { $0.status != .sent }.map {
            UndeliveredMessage(
                outboxId: $0.id, subject: $0.subject, error: $0.error ?? "May have been delivered; check Sent before retrying.")
        }
    }

    /// See `MailService.mailboxes(accountId:)`.
    ///
    /// - Returns: Mailboxes with live counts.
    func mailboxes(accountId: Int64) throws -> [MailboxInfo] {
        defer { mailboxesHold.passThrough() }
        return record("mailboxes") {
            (mailboxList[accountId] ?? []).map { mailbox in
                var counted: MailboxInfo = mailbox
                let ids: [UInt64] = contents[mailbox.id] ?? []
                counted.total = UInt32(ids.count)
                counted.unread = UInt32(ids.filter { messagesByID[$0]?.isRead == false }.count)
                return counted
            }
        }
    }

    /// See `MailService.messages(mailboxId:offset:limit:)`.
    ///
    /// - Returns: One window.
    func messages(mailboxId: Int64, offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        record("messages") {
            let ids: [UInt64] = contents[mailboxId] ?? []
            return Self.window(ids, offset: offset, limit: limit).compactMap { row(id: $0, in: mailboxId) }
        }
    }

    /// See `MailService.searchSorted(query:sort:utcOffsetSeconds:offset:limit:)`;
    /// the sort and offset of each call are kept in `searchOrders`.
    ///
    /// - Returns: One window of hits (in the stored order whatever the sort), with the flags and corrections of `setSearchDetails`.
    func searchSorted(query: String, sort: SearchSort, utcOffsetSeconds: Int32, offset: UInt32, limit: UInt32) throws -> SearchResults {
        if let error = locked({ searchError }) {
            throw error
        }
        return record("search") {
            searchOrders.append(SearchOrder(query: query, sort: sort, utcOffsetSeconds: utcOffsetSeconds))
            let ids: [UInt64] = currentHits(query, sort: sort)
            let rows: [MessageRow] = Self.window(ids, offset: offset, limit: limit).compactMap { id in
                row(id: id, in: confirmedMailbox(of: id)).map { row in
                    var hit: MessageRow = row
                    hit.snippet = [SnippetPart(text: "about ", highlighted: false), SnippetPart(text: query, highlighted: true)]
                    hit.meaningOnly = meaningOnlyHits[query]?.contains(id) ?? false
                    hit.mailboxIds = mailboxesHolding(id)
                    return hit
                }
            }
            return SearchResults(
                total: UInt64(ids.count), rows: rows, corrections: searchCorrections[query] ?? [],
                highlight: Self.highlight(for: query))
        }
    }

    /// The orders of the `searchAmong` calls so far.
    private var amongSorts: [SearchSort] = []

    /// The order of each `searchAmong` call.
    var searchAmongSorts: [SearchSort] {
        locked { amongSorts }
    }

    /// See `MailService.searchAmong(query:sort:utcOffsetSeconds:messageIds:assumed:)`.
    /// It fails with `failSearch` as a search does; the order is kept in `searchAmongSorts`.
    ///
    /// - Returns: The rows of those among the hits of the query.
    func searchAmong(
        query: String, sort: SearchSort, utcOffsetSeconds: Int32, messageIds: [UInt64], assumed: [AssumedFlags]
    ) throws -> [MessageRow] {
        if let error = locked({ searchError }) {
            throw error
        }
        return record("searchAmong") {
            amongSorts.append(sort)
            let hits: Set<UInt64> = Set(currentHits(query, sort: sort, assuming: assumed))
            return messageIds.filter(hits.contains).compactMap { id in
                row(id: id, in: confirmedMailbox(of: id)).map { row in
                    var hit: MessageRow = row
                    hit.mailboxIds = mailboxesHolding(id)
                    return hit
                }
            }
        }
    }

    /// The highlight words the fake search reports: the query's plain words,
    /// lower-cased, in every place (operators such as `in:all` are left out).
    ///
    /// - Parameter query: The query.
    /// - Returns: The words per place.
    static func highlight(for query: String) -> SearchHighlight {
        let words: [String] = query.lowercased().split(separator: " ").map(String.init).filter { !$0.contains(":") }
        return SearchHighlight(subject: words, sender: words, body: words, attachmentNames: words)
    }

    /// `renderMessageHighlighted` calls, in order.
    private(set) var highlightedRenders: [(id: UInt64, terms: [String])] = []

    /// See `MailService.renderMessageHighlighted(messageId:allowRemote:terms:)`:
    /// the plain rendering, with the call kept in `highlightedRenders`.
    func renderMessageHighlighted(messageId: UInt64, allowRemote: Bool, terms: [String]) throws -> RenderedBody {
        let body: RenderedBody = try renderMessage(messageId: messageId, allowRemote: allowRemote)
        locked { highlightedRenders.append((messageId, terms)) }
        return body
    }

    /// `renderMessageLaidOut` calls, in order.
    private(set) var laidOutRenders: [(id: UInt64, terms: [String], layout: MessageLayout)] = []
    /// The messages that are plain text: `isHtml` is false and they are never simplified.
    private var plainTextIDs: Set<UInt64> = []

    /// Make a message plain text, so it cannot be simplified.
    ///
    /// - Parameter id: The message.
    func setPlainText(_ id: UInt64) {
        locked { _ = plainTextIDs.insert(id) }
    }

    /// See `MailService.renderMessageLaidOut(messageId:allowRemote:terms:layout:)`.
    ///
    /// - Parameters:
    ///   - messageId: The message.
    ///   - allowRemote: Whether remote content loads.
    ///   - terms: The words to mark.
    ///   - layout: The layout asked for.
    /// - Returns: The plain rendering; an HTML message asked for simplified
    ///   has "[simple]" before its body and `simplified` set.
    func renderMessageLaidOut(messageId: UInt64, allowRemote: Bool, terms: [String], layout: MessageLayout) throws -> RenderedBody {
        var body: RenderedBody = try renderMessage(messageId: messageId, allowRemote: allowRemote)
        let isPlain: Bool = locked {
            laidOutRenders.append((messageId, terms, layout))
            return plainTextIDs.contains(messageId)
        }
        switch layout {
        case .asSent:
            body.simplified = false
        case .simplified:
            body.simplified = !isPlain
            if !isPlain {
                body.document = "[simple]" + body.document
            }
        }
        return body
    }

    /// See `MailService.renderMessage(messageId:allowRemote:)`.
    ///
    /// - Returns: A tiny document with the message's remote content counts; an
    ///   always-rule for a verified sender wins over `allowRemote`, as in the
    ///   core, unless the message loads only on request.
    func renderMessage(messageId: UInt64, allowRemote: Bool) throws -> RenderedBody {
        locked { renderHook }?(messageId)
        return try recordThrowing("renderMessage") {
            guard messagesByID[messageId] != nil else {
                throw RimuError.NotFound(message: "no message \(messageId)")
            }
            renderRequests.append((messageId, allowRemote))
            let remote = remoteByID[messageId] ?? (images: 0, trackers: 0, sender: "")
            let trust: SenderTrust = senderTrustByID[messageId] ?? (remote.sender.isEmpty ? .noSender : .verified)
            let state: RemoteLoading
            let onlyOnRequest: Bool = onlyOnRequestIDs.contains(messageId)
            if !onlyOnRequest && trust == .verified && !remote.sender.isEmpty && alwaysSenders.contains(remote.sender) {
                state = .alwaysForSender
            } else {
                state = allowRemote ? .loadedOnce : .blocked
            }
            return RenderedBody(
                document: documentsByID[messageId] ?? "<p>Body \(messageId)</p>", hasRemoteContent: remote.images > 0, remoteImages: remote.images,
                trackers: remote.trackers, trackerNames: [], blockedTrackers: [], remote: state, sender: remote.sender,
                senderTrust: trust, needsLightPaper: lightPaperIDs.contains(messageId),
                isHtml: !plainTextIDs.contains(messageId), onlyOnRequest: onlyOnRequest)
        }
    }

    /// See `MailService.setRemoteSender(address:always:)`.
    func setRemoteSender(address: String, always: Bool) throws {
        try recordThrowing("setRemoteSender") {
            if let remoteSenderError {
                throw remoteSenderError
            }
            remoteSenderCalls.append((address, always))
            if always {
                alwaysSenders.insert(address)
            } else {
                alwaysSenders.remove(address)
            }
        }
    }

    /// See `MailService.inlineImage(messageId:contentId:)`.
    ///
    /// - Returns: Always `nil`.
    func inlineImage(messageId: UInt64, contentId: String) throws -> InlineImage? {
        record("inlineImage") { nil }
    }

    /// See `MailService.setRead(mailboxId:messageId:read:)`.
    ///
    /// - Returns: An action id or `nil`.
    func setRead(mailboxId: Int64, messageId: UInt64, read: Bool) throws -> Int64? {
        record("setRead") { changeFlag(messageId) { $0.isRead = read } read: { $0.isRead } }
    }

    /// See `MailService.setStarred(mailboxId:messageId:starred:)`.
    ///
    /// - Returns: An action id or `nil`.
    func setStarred(mailboxId: Int64, messageId: UInt64, starred: Bool) throws -> Int64? {
        if let error = locked({ actionError }) {
            throw error
        }
        return record("setStarred") { changeFlag(messageId) { $0.isStarred = starred } read: { $0.isStarred } }
    }

    /// See `MailService.archive(mailboxId:messageId:)`.
    ///
    /// - Returns: An action id.
    func archive(mailboxId: Int64, messageId: UInt64) throws -> Int64 {
        try recordThrowing("archive") {
            if let actionError {
                throw actionError
            }
            return try moveOut(mailboxId: mailboxId, messageId: messageId, to: .archive)
        }
    }

    /// See `MailService.trash(mailboxId:messageId:)`.
    ///
    /// - Returns: An action id.
    func trash(mailboxId: Int64, messageId: UInt64) throws -> Int64 {
        try recordThrowing("trash") {
            if let actionError {
                throw actionError
            }
            return try moveOut(mailboxId: mailboxId, messageId: messageId, to: .trash)
        }
    }

    /// See `MailService.undo(actionId:)`.
    ///
    /// - Returns: Whether it was undone.
    func undo(actionId: Int64) throws -> Bool {
        if let error = locked({ undoError }) {
            throw error
        }
        return record("undo") {
            guard let revert = undoActions.removeValue(forKey: actionId) else {
                return false
            }
            revert()
            return true
        }
    }

    /// See `MailService.sync(accountId:password:)`; fake, never networked.
    ///
    /// Plays the account's scripted progress first (outside the lock, so other
    /// calls such as search run meanwhile): each step stores its messages at
    /// the top of the inbox, tells the observer and waits `syncStepDelay`.
    /// Then it throws the scripted error, if any.
    ///
    /// - Returns: An empty summary.
    func sync(accountId: Int64, secret password: String) throws -> SyncSummary {
        let (steps, delay, inbox): ([SyncStep], TimeInterval, Int64?) = locked {
            callLog.append("sync")
            syncLog.append(accountId)
            if Thread.isMainThread {
                mainThreadCalls += 1
            }
            syncPasswords[accountId] = password
            let steps: [SyncStep] = syncScripts.removeValue(forKey: accountId) ?? []
            let inbox: Int64? = mailboxList[accountId]?.first { $0.kind == .inbox }?.id
            return (steps, syncStepDelay, inbox)
        }
        let gate: DispatchSemaphore? = locked {
            syncsRunning[accountId, default: 0] += 1
            maxConcurrentSyncs[accountId] = max(maxConcurrentSyncs[accountId] ?? 0, syncsRunning[accountId] ?? 0)
            return syncGates[accountId]
        }
        defer { locked { syncsRunning[accountId, default: 1] -= 1 } }
        if let gate {
            gate.wait()
        }
        if locked({ removingAccounts.contains(accountId) }) {
            throw RimuError.NotFound(message: "the account is being removed")
        }
        for step in steps {
            if let inbox, !step.newMessages.isEmpty {
                receive(step.newMessages, in: inbox)
            }
            let observer: CoreObserver? = locked { self.observer }
            observer?.onEvent(
                event: .syncProgress(accountId: accountId, mailbox: step.mailbox, done: step.done, total: step.total))
            Thread.sleep(forTimeInterval: delay)
        }
        return try locked {
            if let error = syncErrors.removeValue(forKey: accountId) {
                throw error
            }
            return syncSummaries.removeValue(forKey: accountId)
                ?? SyncSummary(sent: 0, sendFailures: 0, newMessages: 0, actionsApplied: 0, actionsRejected: 0, indexed: 0)
        }
    }

    /// Put a message in the outbox as it stands after attempts (tests of the Outbox).
    ///
    /// - Parameters:
    ///   - id: The outbox id.
    ///   - accountID: The account.
    ///   - subject: The subject.
    ///   - to: The recipients (name, address).
    ///   - status: Queued, sending, sent or failed.
    ///   - error: The last failure text.
    ///   - attempts: Failed attempts so far.
    ///   - queuedAt: When it was queued (Unix seconds).
    ///   - notBefore: When its undo-send delay ends; when it was queued, unless given.
    ///   - lastAttempt: When the last attempt failed.
    ///   - attachments: Attachment names.
    func addOutboxEntry(
        id: Int64, accountID: Int64, subject: String, to: [Person], status: OutboxStatus = .queued, error: String? = nil,
        attempts: UInt32 = 0, queuedAt: Int64 = 1_700_000_000, notBefore: Int64? = nil, lastAttempt: Int64? = nil,
        attachments: [String] = []
    ) {
        locked {
            let entry: OutboxEntry = OutboxEntry(
                id: id, accountId: accountID, fromAddress: "", subject: subject, recipients: to.map(\.email), status: status,
                error: error, attempts: attempts, queuedAt: queuedAt, notBefore: notBefore ?? queuedAt,
                lastAttempt: lastAttempt)
            outboxEntries.append((accountID, entry))
            outboxDrafts[id] = DraftInfo(
                accountId: accountID, fromAddress: nil, to: to.map(\.email), cc: [], bcc: [], subject: subject,
                markdown: "Body of \(subject)", inReplyTo: nil,
                attachments: attachments.map { DraftFile(filename: $0, mime: "application/pdf", data: Data([1]), inlineCid: nil) })
            outgoingPeople[id] = to
        }
    }

    /// Change how far a message in the Outbox is.
    ///
    /// - Parameters:
    ///   - id: The outbox id.
    ///   - status: Its new status.
    func markOutgoing(_ id: Int64, as status: OutboxStatus) {
        locked {
            guard let index = outboxEntries.firstIndex(where: { $0.entry.id == id }) else {
                return
            }
            outboxEntries[index].entry.status = status
        }
    }

    /// Whether nothing was ever queued in the Outbox by a send.
    var outboxWasEmpty: Bool {
        locked { sentDrafts.isEmpty && scheduledSends.isEmpty }
    }

    /// See `MailService.waitingOutbox()`.
    ///
    /// - Returns: Queued, sending and failed messages of all accounts, newest first.
    func waitingOutbox() throws -> [OutboxEntry] {
        defer { pass("waitingOutbox", .after) }
        pass("waitingOutbox", .before)
        return record("waitingOutbox") {
            outboxEntries.map(\.entry).filter { entry in
                switch entry.status {
                case .queued, .sending, .failed: return true
                case .sent: return false
                }
            }.sorted { ($0.queuedAt, $0.id) > ($1.queuedAt, $1.id) }
        }
    }

    /// See `MailService.outgoingMessage(outboxId:)`.
    ///
    /// - Returns: The message, or `nil` when gone.
    func outgoingMessage(outboxId: Int64) throws -> OutgoingMessage? {
        record("outgoingMessage") {
            guard let draft = outboxDrafts[outboxId], outboxEntries.contains(where: { $0.entry.id == outboxId }) else {
                return nil
            }
            let people: [Person] = outgoingPeople[outboxId] ?? draft.to.map { Person(name: nil, email: $0) }
            return OutgoingMessage(
                document: "<p>\(draft.markdown)</p>", to: people, cc: [], bcc: draft.bcc,
                attachments: draft.attachments.filter { $0.inlineCid == nil }
                    .map { AttachmentInfo(filename: $0.filename, mime: $0.mime, size: UInt64($0.data.count)) },
                quotedDocument: draft.quoted.map { "<html><body>\($0.html)</body></html>" },
                quotedKind: draft.quoted.map { _ in draft.inReplyTo == nil ? .forwarded : .replied },
                quotedNeedsLightPaper: draft.quoted != nil && quotedNeedsLightPaper,
                quotedSender: (draft.forwardOf ?? draft.inReplyTo).flatMap { messagesByID[$0] }
                    .map { MessageFormatting.sender(of: $0) } ?? "",
                quotedDate: (draft.forwardOf ?? draft.inReplyTo).flatMap { messagesByID[$0] }?.date)
        }
    }

    /// See `MailService.outgoingInlineImage(outboxId:contentId:)`.
    ///
    /// - Returns: `nil` (the fake has no inline images).
    func outgoingInlineImage(outboxId: Int64, contentId: String) throws -> InlineImage? {
        record("outgoingInlineImage") { nil }
    }

    /// See `MailService.outgoingAttachment(outboxId:index:)`.
    ///
    /// - Returns: The attachment, if any.
    func outgoingAttachment(outboxId: Int64, index: UInt32) throws -> AttachmentFile? {
        record("outgoingAttachment") {
            let files: [DraftFile] = outboxDrafts[outboxId]?.attachments ?? []
            guard files.indices.contains(Int(index)) else {
                return nil
            }
            let file: DraftFile = files[Int(index)]
            return AttachmentFile(filename: file.filename, mime: file.mime, data: file.data)
        }
    }

    /// See `MailService.retrySend(outboxId:)`: makes it queued and due.
    ///
    /// - Returns: Whether it was waiting (queued or failed).
    func retrySend(outboxId: Int64) throws -> Bool {
        record("retrySend") {
            guard let index = outboxEntries.firstIndex(where: { $0.entry.id == outboxId }) else {
                return false
            }
            switch outboxEntries[index].entry.status {
            case .queued, .failed:
                break
            case .sending, .sent:
                return false
            }
            outboxEntries[index].entry.status = .queued
            outboxEntries[index].entry.notBefore = 0
            return true
        }
    }

    /// See `MailService.threadOutgoing(threadId:)`: the queued and failed
    /// entries whose draft answers (`inReplyTo`) or forwards (`forwardOf`) a
    /// message of the thread, or that `setOutgoingThread` put there, oldest first.
    ///
    /// - Parameter threadId: The thread.
    /// - Returns: The waiting entries.
    func threadOutgoing(threadId: Int64) throws -> [OutboxEntry] {
        locked { threadOutgoingHook }?()
        let delay: TimeInterval = locked { threadOutgoingDelay }
        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        return record("threadOutgoing") {
            outboxEntries.map(\.entry).filter { entry in
                switch entry.status {
                case .queued, .sending, .failed: return outgoingThreadLocked(entry.id) == threadId
                case .sent: return false
                }
            }.sorted { ($0.queuedAt, $0.id) < ($1.queuedAt, $1.id) }
        }
    }

    /// See `MailService.outgoingThread(outboxId:)`.
    ///
    /// - Parameter outboxId: The entry.
    /// - Returns: Its thread, or `nil`.
    func outgoingThread(outboxId: Int64) throws -> Int64? {
        record("outgoingThread") { outgoingThreadLocked(outboxId) }
    }

    /// The thread of an outbox entry (call with the lock held).
    ///
    /// - Parameter id: The entry.
    /// - Returns: The explicit thread, else the thread of the message its draft answers or forwards.
    private func outgoingThreadLocked(_ id: Int64) -> Int64? {
        guard outboxEntries.contains(where: { $0.entry.id == id }) else {
            return nil
        }
        if let explicit = outgoingThreads[id] {
            return explicit
        }
        let draft: DraftInfo? = outboxDrafts[id]
        return (draft?.inReplyTo ?? draft?.forwardOf).flatMap { messagesByID[$0]?.threadId }
    }

    /// Put an outbox entry in a thread (tests of the outgoing rows).
    ///
    /// - Parameters:
    ///   - outboxID: The entry.
    ///   - threadID: The thread.
    func setOutgoingThread(_ outboxID: Int64, threadID: Int64) {
        locked { outgoingThreads[outboxID] = threadID }
    }

    /// Change an outbox entry in place (tests of the outgoing rows' states).
    ///
    /// - Parameters:
    ///   - id: The entry.
    ///   - change: The change.
    func updateOutboxEntry(_ id: Int64, _ change: (inout OutboxEntry) -> Void) {
        locked {
            if let index = outboxEntries.firstIndex(where: { $0.entry.id == id }) {
                change(&outboxEntries[index].entry)
            }
        }
    }

    /// See `MailService.outgoingToDraft(outboxId:)`: takes it out of the
    /// queue and saves it as a draft; like the core, refuses one being sent.
    ///
    /// - Returns: The saved draft, or `nil` when it is gone.
    func outgoingToDraft(outboxId: Int64) throws -> TakenBack? {
        defer { pass("outgoingToDraft", .after) }
        pass("outgoingToDraft", .before)
        return try recordThrowing("outgoingToDraft") {
            if let takeBackError {
                throw takeBackError
            }
            guard let index = outboxEntries.firstIndex(where: { $0.entry.id == outboxId }),
                let draft = outboxDrafts[outboxId].map(Self.asAttached)
            else {
                return nil
            }
            switch outboxEntries[index].entry.status {
            case .queued, .failed:
                break
            case .sending:
                throw RimuError.Invalid(message: "the message is already being sent")
            case .sent:
                return nil
            }
            outboxEntries.remove(at: index)
            nextDraftID += 1
            savedDrafts[nextDraftID] = (draft, draftClock)
            cancelledDrafts[nextDraftID] = draft
            return TakenBack(draftId: nextDraftID, draft: draft)
        }
    }

    /// A message that was queued as the draft it becomes again: like the
    /// core, with the images it has smaller copies of as they were attached.
    ///
    /// - Parameter sent: The draft as it was sent.
    /// - Returns: The draft with the originals.
    private static func asAttached(_ sent: DraftInfo) -> DraftInfo {
        var draft: DraftInfo = sent
        draft.attachments = sent.attachments.map { file in
            guard let original = file.original else {
                return file
            }
            return DraftFile(
                filename: original.filename, mime: original.mime, data: original.data, inlineCid: file.inlineCid,
                reduceFileSize: file.reduceFileSize)
        }
        return draft
    }

    /// See `MailService.deliver(accountId:secret:)`: records the call, marks
    /// the account's queued outbox entries sent and reports them (plus any
    /// scripted counts), throws a scripted error, and can be held open.
    ///
    /// - Returns: The summary.
    func deliver(accountId: Int64, secret: String) throws -> DeliverySummary {
        let gate: DispatchSemaphore? = locked {
            deliverCalls.append(accountId)
            deliveriesRunning[accountId, default: 0] += 1
            maxConcurrentDeliveries[accountId] = max(maxConcurrentDeliveries[accountId] ?? 0, deliveriesRunning[accountId] ?? 0)
            return deliverGates[accountId]
        }
        defer { locked { deliveriesRunning[accountId, default: 1] -= 1 } }
        gate?.wait()
        if locked({ removingAccounts.contains(accountId) }) {
            throw RimuError.NotFound(message: "the account is being removed")
        }
        return try locked {
            if let error = deliverErrors.removeValue(forKey: accountId) {
                throw error
            }
            var sent: UInt32 = 0
            for index in outboxEntries.indices where outboxEntries[index].account == accountId {
                if case .queued = outboxEntries[index].entry.status {
                    outboxEntries[index].entry.status = .sent
                    sent += 1
                }
            }
            outboxEntries.removeAll { entry in
                if case .sent = entry.entry.status { return true }
                return false
            }
            let scripted: DeliverySummary? = deliverSummaries.removeValue(forKey: accountId)
            return DeliverySummary(
                sent: sent + (scripted?.sent ?? 0), sendFailures: scripted?.sendFailures ?? 0,
                actionsApplied: scripted?.actionsApplied ?? 0, actionsRejected: scripted?.actionsRejected ?? 0,
                lostUndos: scripted?.lostUndos ?? [])
        }
    }

    /// Script the next delivery of an account.
    ///
    /// - Parameters:
    ///   - summary: Counts added to what the fake sends, and the lost Undos.
    ///   - accountID: The account.
    func setDeliverySummary(_ summary: DeliverySummary, for accountID: Int64) {
        locked { deliverSummaries[accountID] = summary }
    }

    /// Make the next delivery of an account throw.
    ///
    /// - Parameters:
    ///   - error: The error.
    ///   - accountID: The account.
    func failDelivery(with error: Error, for accountID: Int64) {
        locked { deliverErrors[accountID] = error }
    }

    /// Hold the next deliveries of an account open until `releaseDelivery`.
    ///
    /// - Parameter accountID: The account.
    func holdDelivery(for accountID: Int64) {
        locked { deliverGates[accountID] = DispatchSemaphore(value: 0) }
    }

    /// Let a held delivery of an account finish.
    ///
    /// - Parameter accountID: The account.
    func releaseDelivery(for accountID: Int64) {
        let gate: DispatchSemaphore? = locked { deliverGates.removeValue(forKey: accountID) }
        gate?.signal()
    }

    /// Deliveries of an account running now.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The count.
    func runningDeliveries(of accountID: Int64) -> Int {
        locked { deliveriesRunning[accountID] ?? 0 }
    }

    /// The most deliveries of an account that ever ran at once.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The count.
    func mostConcurrentDeliveries(of accountID: Int64) -> Int {
        locked { maxConcurrentDeliveries[accountID] ?? 0 }
    }

    /// Hold the next syncs of an account open (blocked off the main thread)
    /// until `releaseSync` (a long first download).
    ///
    /// - Parameter accountID: The account.
    func holdSync(for accountID: Int64) {
        locked { syncGates[accountID] = DispatchSemaphore(value: 0) }
    }

    /// Let a held sync of an account finish; later syncs run freely.
    ///
    /// - Parameter accountID: The account.
    func releaseSync(for accountID: Int64) {
        let gate: DispatchSemaphore? = locked { syncGates.removeValue(forKey: accountID) }
        gate?.signal()
    }

    /// How many syncs of an account are running now.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The count.
    func runningSyncs(of accountID: Int64) -> Int {
        locked { syncsRunning[accountID] ?? 0 }
    }

    /// The most syncs of an account that ever ran at once.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The count.
    func mostConcurrentSyncs(of accountID: Int64) -> Int {
        locked { maxConcurrentSyncs[accountID] ?? 0 }
    }

    /// One scripted progress step of a fake sync.
    struct SyncStep: Sendable {
        /// The mailbox reported.
        let mailbox: String
        /// Messages stored so far.
        let done: UInt64
        /// Messages on the server.
        let total: UInt64
        /// Messages that arrive in the inbox with this step, newest first.
        var newMessages: [UInt64] = []
    }

    /// Script the next sync of an account.
    ///
    /// - Parameters:
    ///   - steps: Progress steps, in order.
    ///   - accountID: The account.
    ///   - delay: Seconds to wait after each step.
    func scriptSync(_ steps: [SyncStep], for accountID: Int64, delay: TimeInterval = 0.01) {
        locked {
            syncScripts[accountID] = steps
            syncStepDelay = delay
        }
    }

    /// See `MailService.messageDetails(messageId:)`.
    ///
    /// - Returns: The set details, or details made from the row.
    func messageDetails(messageId: UInt64) throws -> MessageDetailsInfo {
        try recordThrowing("messageDetails") {
            if let details = detailsByID[messageId] {
                return details
            }
            guard let row = messagesByID[messageId] else {
                throw RimuError.NotFound(message: "no message \(messageId)")
            }
            return MessageDetailsInfo(
                from: [Person(name: row.fromName, email: row.fromEmail ?? "")],
                to: [Person(name: "Me", email: "me@example.com")],
                cc: [],
                subject: row.subject,
                attachments: [],
                mailboxId: mailboxContaining(messageId)
            )
        }
    }

    /// See `MailService.replyDraft(messageId:replyAll:)`.
    ///
    /// - Returns: A reply to the sender (and the cc'd people for reply all),
    ///   quoting in its Markdown, or carrying its original apart after
    ///   `setRepliesCarryOriginal(true)`.
    func replyDraft(messageId: UInt64, replyAll: Bool) throws -> DraftInfo {
        withholding(try wholeReplyDraft(messageId: messageId, replyAll: replyAll), messageID: messageId)
    }

    /// `replyDraft` with the original also of encrypted mail.
    ///
    /// - Returns: The reply.
    func wholeReplyDraft(messageId: UInt64, replyAll: Bool) throws -> DraftInfo {
        let delay: TimeInterval = locked { replyDraftDelay }
        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        defer { locked { replyDraftHook }?(messageId) }
        return try recordThrowing("replyDraft") {
            guard let row = messagesByID[messageId] else {
                throw RimuError.NotFound(message: "no message \(messageId)")
            }
            let cc: [String] = replyAll ? (detailsByID[messageId]?.cc.map(\.email) ?? ["carl@example.com"]) : []
            return DraftInfo(
            accountId: accountList.first?.id ?? 1, fromAddress: nil,
                to: [row.fromEmail ?? ""],
                cc: cc,
                bcc: [],
                subject: "Re: \(row.subject)",
                markdown: repliesCarryOriginal ? "\n\n" : "\n\n> quoted \(messageId)",
                inReplyTo: messageId,
                attachments: [],
                quoted: repliesCarryOriginal ? Self.replyOriginal(of: messageId) : nil
            )
        }
    }

    /// See `MailService.forwardDraft(messageId:)`.
    ///
    /// - Returns: A forward: no recipients, "Fwd:" subject, two empty lines
    ///   as Markdown, the original in `quoted` (with an `<img>` per inline
    ///   image added by `addForwardInlineImage`), the attachments and those
    ///   images, `forwardOf` the message.
    func forwardDraft(messageId: UInt64) throws -> DraftInfo {
        withholding(try wholeForwardDraft(messageId: messageId), messageID: messageId)
    }

    /// `forwardDraft` with the original also of encrypted mail.
    ///
    /// - Returns: The forward.
    func wholeForwardDraft(messageId: UInt64) throws -> DraftInfo {
        try recordThrowing("forwardDraft") {
            if let forwardError {
                throw forwardError
            }
            guard let row = messagesByID[messageId] else {
                throw RimuError.NotFound(message: "no message \(messageId)")
            }
            let inline: [DraftFile] = forwardInlineImages[messageId] ?? []
            let images: String = inline.compactMap(\.inlineCid)
                .map { "<img src=\"\(Self.cidReference($0))\">" }.joined()
            return DraftInfo(
            accountId: accountList.first?.id ?? 1, fromAddress: nil,
                to: [],
                cc: [],
                bcc: [],
                subject: "Fwd: \(row.subject)",
                markdown: "\n\n",
                inReplyTo: nil,
                forwardOf: messageId,
                attachments: (attachmentFiles[messageId] ?? []).map {
                    DraftFile(filename: $0.filename, mime: $0.mime, data: $0.data, inlineCid: nil)
                } + inline,
                quoted: QuotedOriginal(
                    html: "<div>Forwarded message</div><p>Body \(messageId)</p>\(images)",
                    text: "---------- Forwarded message ----------\nBody \(messageId)")
            )
        }
    }

    /// See `MailService.renderQuoted(html:forwardOf:)`.
    ///
    /// - Returns: A tiny document wrapping the HTML, `cid:` sources as
    ///   `rimu-cid:`; the sender ("Sender N") and date of a known message
    ///   `forwardOf`; a reply's original (it holds a `cite` quote) as `.replied`.
    func renderQuoted(html: String, forwardOf: UInt64?) throws -> QuotedDocument {
        let delay: TimeInterval = locked { renderQuotedDelay }
        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        return record("renderQuoted") {
            renderedQuoted.append((html, forwardOf))
            let row: MessageRow? = forwardOf.flatMap { messagesByID[$0] }
            return QuotedDocument(
                document: "<html><body>\(html.replacingOccurrences(of: "\"cid:", with: "\"rimu-cid:"))</body></html>",
                needsLightPaper: quotedNeedsLightPaper,
                kind: html.contains("<blockquote type=\"cite\"") ? .replied : .forwarded,
                sender: row.map { MessageFormatting.sender(of: $0) } ?? "",
                date: row?.date)
        }
    }

    /// See `MailService.remoteSenders()`.
    ///
    /// - Returns: The always-allowed senders, sorted.
    func remoteSenders() throws -> [String] {
        try refuseRead("remoteSenders")
        return record("remoteSenders") { alwaysSenders.sorted() }
    }

    /// See `MailService.previewMarkdown(markdown:)`.
    ///
    /// - Returns: A tiny document wrapping the Markdown.
    func previewMarkdown(markdown: String) -> String {
        record("previewMarkdown") {
            previewedMarkdown.append(markdown)
            return "<p>\(markdown)</p>"
        }
    }

    /// The draft of the newest message in the Outbox (Send or Send Later).
    var lastQueuedDraft: DraftInfo? {
        locked { outboxDrafts.max { $0.key < $1.key }?.value }
    }

    /// See `MailService.send(draft:savedDraftId:undoSeconds:)`; fake, never sends. Deletes the saved draft.
    ///
    /// - Returns: A new outbox id.
    func send(draft: DraftInfo, savedDraftId: Int64?, undoSeconds: UInt32) throws -> Int64 {
        let delay: TimeInterval = locked { sendDelay }
        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        defer { pass("send", .after) }
        pass("send", .before)
        let draft: DraftInfo = try checkingSender(draft)
        return try recordThrowing("send") {
            try refuseRemoved(draft.accountId)
            if let sendError {
                throw sendError
            }
            sentUndoSecondsLog.append(undoSeconds)
            sentDrafts.append(draft)
            sentSavedDraftIDs.append(savedDraftId)
            if let savedDraftId {
                savedDrafts[savedDraftId] = nil
                leftDraftsByID[savedDraftId] = nil
            }
            let id: Int64 = nextOutboxID
            nextOutboxID += 1
            let entry: OutboxEntry = OutboxEntry(
                id: id, accountId: draft.accountId, fromAddress: draft.fromAddress ?? "", subject: draft.subject,
                recipients: draft.to + draft.cc + draft.bcc, status: .queued, error: nil, attempts: 0,
                queuedAt: outboxClock, notBefore: outboxClock + 5, lastAttempt: nil,
                preview: draft.markdown.split(separator: "\n").first.map(String.init) ?? "")
            outboxEntries.append((draft.accountId, entry))
            outboxDrafts[id] = draft
            return id
        }
    }

    /// See `MailService.cancelSend(outboxId:)`.
    ///
    /// - Returns: Whether the entry was still queued (or failed).
    func cancelSend(outboxId: Int64) throws -> Bool {
        defer { pass("cancelSend", .after) }
        pass("cancelSend", .before)
        return record("cancelSend") {
            cancelledSends.append(outboxId)
            let before: Int = outboxEntries.count
            outboxEntries.removeAll { entry in
                guard entry.entry.id == outboxId else {
                    return false
                }
                switch entry.entry.status {
                case .queued, .failed: return true
                case .sending, .sent: return false
                }
            }
            return outboxEntries.count < before
        }
    }

    /// See `MailService.outbox(accountId:)`.
    ///
    /// - Returns: The account's entries.
    func outbox(accountId: Int64) throws -> [OutboxEntry] {
        record("outbox") { outboxEntries.filter { $0.account == accountId }.map(\.entry) }
    }

    /// See `MailService.smartMailboxes()`.
    ///
    /// - Returns: All seven smart mailboxes with counts from the fake's mailboxes.
    func smartMailboxes() throws -> [SmartMailboxInfo] {
        record("smartMailboxes") {
            let kinds: [SmartMailbox] = [.allInboxes, .starred, .snoozed, .drafts, .sent, .archive, .spam, .trash]
            return kinds.map { kind in
                let ids: [UInt64] = smartIDs(kind)
                let unread: Int = ids.filter { messagesByID[$0]?.isRead == false }.count
                return SmartMailboxInfo(kind: kind, total: UInt32(ids.count), unread: UInt32(unread))
            }
        }
    }

    /// See `MailService.smartMessages(kind:offset:limit:)`.
    ///
    /// - Returns: One window of the smart mailbox, each row naming its mailbox.
    func smartMessages(kind: SmartMailbox, offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        record("smartMessages") {
            Self.window(smartIDs(kind), offset: offset, limit: limit).compactMap { row(id: $0, in: mailboxContaining($0)) }
        }
    }

    /// See `MailService.attachment(messageId:index:)`.
    ///
    /// - Returns: The file at that position, or `nil`.
    func attachment(messageId: UInt64, index: UInt32) throws -> AttachmentFile? {
        locked { attachmentHook }?()
        return record("attachment") {
            let files: [AttachmentFile] = attachmentFiles[messageId] ?? []
            return files.indices.contains(Int(index)) ? files[Int(index)] : nil
        }
    }

    /// See `MailService.contactDetails(email:)`.
    ///
    /// - Returns: The details set with `setContact(_:for:)`.
    func contactDetails(email: String) throws -> ContactDetails? {
        record("contactDetails") { contacts[email.lowercased()] }
    }

    /// See `MailService.suggestRecipients(typed:limit:)`.
    ///
    /// - Returns: Address-book people whose name or address contains the text.
    func suggestRecipients(typed: String, limit: UInt32) throws -> [Person] {
        locked { suggestHook }?()
        return record("suggestRecipients") {
            suggestionQueries.append(typed)
            let needle: String = typed.lowercased()
            let hits: [Person] = addressBook.filter {
                $0.email.lowercased().contains(needle) || ($0.name?.lowercased().contains(needle) ?? false)
            }
            return Array(hits.prefix(Int(limit)))
        }
    }

    /// See `MailService.mailboxConversations(mailboxId:offset:limit:)`.
    ///
    /// - Returns: One row per thread (its newest message in the mailbox).
    func mailboxConversations(mailboxId: Int64, offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        let page: [MessageRow] = record("mailboxConversations") {
            let rows: [MessageRow] = conversationRows(contents[mailboxId] ?? [], mailbox: { _ in mailboxId })
            return Self.window(rows, offset: offset, limit: limit)
        }
        listHold.passThrough()
        if let error = locked({ listError }) {
            throw error
        }
        return page
    }

    /// See `MailService.mailboxesConversations(mailboxIds:offset:limit:)`.
    ///
    /// - Returns: One row per thread across the mailboxes, newest first, each naming its mailbox.
    func mailboxesConversations(mailboxIds: [Int64], offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        record("mailboxesConversations") {
            mailboxesCalls.append(mailboxIds)
            var owner: [UInt64: Int64] = [:]
            for mailbox in mailboxIds {
                for id in contents[mailbox] ?? [] where owner[id] == nil {
                    owner[id] = mailbox
                }
            }
            let ids: [UInt64] = owner.keys.sorted { (messagesByID[$0]?.date ?? 0, $0) > (messagesByID[$1]?.date ?? 0, $1) }
            let rows: [MessageRow] = conversationRows(ids, mailbox: { owner[$0] })
            return Self.window(rows, offset: offset, limit: limit)
        }
    }

    /// See `MailService.smartConversations(kind:offset:limit:)`.
    ///
    /// - Returns: One row per thread of the smart mailbox.
    func smartConversations(kind: SmartMailbox, offset: UInt32, limit: UInt32) throws -> [MessageRow] {
        record("smartConversations") {
            let rows: [MessageRow] = conversationRows(smartIDs(kind), mailbox: { self.mailboxContaining($0) })
            return Self.window(rows, offset: offset, limit: limit)
        }
    }

    /// See `ListFilterService.mailboxConversationsFiltered(mailboxId:filter:keepThreads:offset:limit:)`.
    ///
    /// - Returns: The mailbox's conversation rows that pass the filters or are kept.
    func mailboxConversationsFiltered(
        mailboxId: Int64, filter: ListFilter, keepThreads: [Int64], offset: UInt32, limit: UInt32
    ) throws -> [MessageRow] {
        record("mailboxConversationsFiltered") {
            filteredCalls.append(FilteredCall(filter: filter, keepThreads: keepThreads))
            let rows: [MessageRow] = conversationRows(contents[mailboxId] ?? [], mailbox: { _ in mailboxId })
            return Self.window(Self.passing(rows, filter: filter, keep: keepThreads), offset: offset, limit: limit)
        }
    }

    /// See `ListFilterService.mailboxesConversationsFiltered(mailboxIds:filter:keepThreads:offset:limit:)`.
    ///
    /// - Returns: The mailboxes' conversation rows that pass the filters or are kept.
    func mailboxesConversationsFiltered(
        mailboxIds: [Int64], filter: ListFilter, keepThreads: [Int64], offset: UInt32, limit: UInt32
    ) throws -> [MessageRow] {
        record("mailboxesConversationsFiltered") {
            filteredCalls.append(FilteredCall(filter: filter, keepThreads: keepThreads))
            var owner: [UInt64: Int64] = [:]
            for mailbox in mailboxIds {
                for id in contents[mailbox] ?? [] where owner[id] == nil {
                    owner[id] = mailbox
                }
            }
            let ids: [UInt64] = owner.keys.sorted { (messagesByID[$0]?.date ?? 0, $0) > (messagesByID[$1]?.date ?? 0, $1) }
            let rows: [MessageRow] = conversationRows(ids, mailbox: { owner[$0] })
            return Self.window(Self.passing(rows, filter: filter, keep: keepThreads), offset: offset, limit: limit)
        }
    }

    /// See `ListFilterService.smartConversationsFiltered(kind:filter:keepThreads:offset:limit:)`.
    ///
    /// - Returns: The smart mailbox's conversation rows that pass the filters or are kept.
    func smartConversationsFiltered(
        kind: SmartMailbox, filter: ListFilter, keepThreads: [Int64], offset: UInt32, limit: UInt32
    ) throws -> [MessageRow] {
        record("smartConversationsFiltered") {
            filteredCalls.append(FilteredCall(filter: filter, keepThreads: keepThreads))
            let rows: [MessageRow] = conversationRows(smartIDs(kind), mailbox: { self.mailboxContaining($0) })
            return Self.window(Self.passing(rows, filter: filter, keep: keepThreads), offset: offset, limit: limit)
        }
    }

    /// The conversation rows that pass quick filters, judged by the row
    /// itself (the fake does not look inside conversations), plus the kept ones.
    ///
    /// - Parameters:
    ///   - rows: The unfiltered rows.
    ///   - filter: The filters.
    ///   - keep: Thread ids that pass whatever their state.
    /// - Returns: The rows, in the same order.
    private static func passing(_ rows: [MessageRow], filter: ListFilter, keep: [Int64]) -> [MessageRow] {
        rows.filter { row in
            if keep.contains(row.threadId) {
                return true
            }
            return (!filter.unread || !row.isRead) && (!filter.starred || row.isStarred)
                && (!filter.attachments || row.hasAttachments)
        }
    }

    /// See `MailService.threadMessages(threadId:openedMessage:)`. The fake
    /// has no Trash or Drafts rule: it returns every message of the thread.
    ///
    /// - Returns: The thread's messages, oldest first, each naming its mailbox.
    func threadMessages(threadId: Int64, openedMessage: UInt64?, openedFrom: Int64?) throws -> [MessageRow] {
        try locked { threadMessagesHook }?()
        return record("threadMessages") {
            // As the core does: thrown away mail only in a conversation opened from there.
            let mailboxes: [MailboxInfo] = mailboxList.values.flatMap { $0 }
            let thrownAway: Set<Int64> = Set(mailboxes.filter { $0.kind == .trash || $0.kind == .junk }.map(\.id))
            let copies: (UInt64) -> Set<Int64> = { id in Set(self.contents.filter { $0.value.contains(id) }.keys) }
            let opened: Set<Int64> = openedFrom.map { [$0] } ?? openedMessage.map(copies) ?? []
            return messagesByID.values
                .filter { message in
                    let own: Set<Int64> = message.threadId == threadId ? copies(message.id) : []
                    return !own.subtracting(thrownAway).isEmpty || !own.intersection(opened).isEmpty
                }
                .sorted { ($0.date ?? 0, $0.id) < ($1.date ?? 0, $1.id) }
                .compactMap { row(id: $0.id, in: mailboxContaining($0.id)) }
        }
    }

    /// See `MailService.archiveThread(mailboxId:threadId:)`.
    ///
    /// - Returns: One action id per message moved.
    func archiveThread(mailboxId: Int64, threadId: Int64) throws -> [Int64] {
        locked { archiveThreadHook }?()
        return try recordThrowing("archiveThread") {
            if let error = archiveError ?? actionError {
                throw error
            }
            return try moveThread(mailboxId: mailboxId, threadId: threadId, to: .archive)
        }
    }

    /// See `MailService.snoozeThread(threadId:until:)`.
    func snoozeThread(threadId: Int64, until: Int64) throws {
        locked { snoozeThreadHook }?()
        try recordThrowing("snoozeThread") {
            if let snoozeError {
                throw snoozeError
            }
            snoozes[threadId] = until
            returnedThreads[threadId] = nil
        }
    }

    /// See `MailService.unsnoozeThread(threadId:)`.
    ///
    /// - Returns: The time it was snoozed until, if it was.
    func unsnoozeThread(threadId: Int64) throws -> Int64? {
        try recordThrowing("unsnoozeThread") {
            if let snoozeError {
                throw snoozeError
            }
            return snoozes.removeValue(forKey: threadId)
        }
    }

    /// See `MailService.returnDueSnoozes()`: against `snoozeClock`.
    ///
    /// - Returns: The first message of each returned conversation.
    func returnDueSnoozes() throws -> [MessageRow] {
        record("returnDueSnoozes") {
            let due: [Int64] = snoozes.filter { $0.value <= snoozeClock }.keys.sorted()
            for thread in due {
                snoozes[thread] = nil
                returnedThreads[thread] = snoozeClock
            }
            return due.compactMap { thread in
                guard var row = messagesByID.values.filter({ $0.threadId == thread }).min(by: { $0.id < $1.id }) else {
                    return nil
                }
                row.mailboxId = mailboxContaining(row.id)
                row.returnedAt = snoozeClock
                return row
            }
        }
    }

    /// See `MailService.nextSnoozeDue()`.
    ///
    /// - Returns: The earliest time, if anything is snoozed.
    func nextSnoozeDue() throws -> Int64? {
        record("nextSnoozeDue") { snoozes.values.min() }
    }

    /// See `MailService.clearReturned(threadId:)`.
    func clearReturned(threadId: Int64) throws {
        record("clearReturned") { returnedThreads[threadId] = nil }
    }

    /// See `MailService.sendScheduled(draft:savedDraftId:sendAt:)`: queues a
    /// scheduled entry, like `send` does a plain one.
    ///
    /// - Returns: The new outbox id (700 and up).
    func sendScheduled(draft: DraftInfo, savedDraftId: Int64?, sendAt: Int64) throws -> Int64 {
        defer { pass("sendScheduled", .after) }
        pass("sendScheduled", .before)
        let draft: DraftInfo = try checkingSender(draft)
        return try recordThrowing("sendScheduled") {
            try refuseRemoved(draft.accountId)
            if let sendError {
                throw sendError
            }
            scheduledSends.append(sendAt)
            if let savedDraftId {
                leftDraftsByID[savedDraftId] = nil
            }
            let id: Int64 = 700 + Int64(scheduledSends.count)
            let entry: OutboxEntry = OutboxEntry(
                id: id, accountId: draft.accountId, fromAddress: draft.fromAddress ?? "", subject: draft.subject,
                recipients: draft.to, status: .queued, error: nil, attempts: 0, queuedAt: 1_700_000_000, notBefore: sendAt,
                lastAttempt: nil, preview: "", scheduled: true)
            outboxEntries.append((draft.accountId, entry))
            outboxDrafts[id] = draft
            return id
        }
    }

    /// See `MailService.sendNow(outboxId:)`.
    ///
    /// - Returns: Whether the entry was waiting.
    func sendNow(outboxId: Int64) throws -> Bool {
        record("sendNow") {
            guard let index = outboxEntries.firstIndex(where: { $0.entry.id == outboxId && $0.entry.status == .queued }) else {
                return false
            }
            outboxEntries[index].entry.notBefore = 0
            outboxEntries[index].entry.scheduled = false
            return true
        }
    }

    /// See `MailService.nextOutgoingDue()`.
    ///
    /// - Returns: The earliest time a scheduled entry waits for.
    func nextOutgoingDue() throws -> Int64? {
        record("nextOutgoingDue") {
            outboxEntries.map(\.entry).filter { $0.status == .queued && $0.scheduled }.map(\.notBefore).min()
        }
    }

    /// See `MailService.unsubscribeOffer(messageId:)`.
    ///
    /// - Returns: The offer set with `setUnsubscribeOffer`, if any.
    func unsubscribeOffer(messageId: UInt64) throws -> UnsubscribeOffer? {
        record("unsubscribeOffer") { unsubscribeOffers[messageId] }
    }

    /// See `MailService.unsubscribeOneClick(messageId:)`: waits while held
    /// (`holdUnsubscribe`), then remembers the offer's sender, or throws
    /// `unsubscribeError`.
    func unsubscribeOneClick(messageId: UInt64) throws {
        let gate: DispatchSemaphore? = locked { unsubscribeGate }
        gate?.wait()
        try recordThrowing("unsubscribeOneClick") {
            if let unsubscribeError {
                throw unsubscribeError
            }
            guard let offer = unsubscribeOffers[messageId] else {
                throw RimuError.NotFound(message: "no offer")
            }
            unsubscribeRequested.insert(offer.sender.lowercased())
        }
    }

    /// See `MailService.unsubscribeEmail(messageId:undoSeconds:)`: queues an
    /// outbox entry to the offer's address and remembers the sender, or
    /// throws `unsubscribeError`.
    ///
    /// - Returns: The new outbox id (900 and up).
    func unsubscribeEmail(messageId: UInt64, undoSeconds: UInt32) throws -> Int64 {
        try recordThrowing("unsubscribeEmail") {
            if let unsubscribeError {
                throw unsubscribeError
            }
            guard let offer = unsubscribeOffers[messageId], case .email(let address) = offer.method else {
                throw RimuError.NotFound(message: "no email offer")
            }
            unsubscribeEmailDelays.append(undoSeconds)
            let id: Int64 = 900 + Int64(unsubscribeEmailDelays.count)
            let entry: OutboxEntry = OutboxEntry(
                id: id, accountId: 1, fromAddress: offer.ownAddress, subject: "unsubscribe", recipients: [address],
                status: .queued, error: nil, attempts: 0, queuedAt: 1_700_000_000, notBefore: 1_700_000_000, lastAttempt: nil)
            outboxEntries.append((1, entry))
            unsubscribeRequested.insert(offer.sender.lowercased())
            return id
        }
    }

    /// See `MailService.setUnsubscribeRequested(address:requested:)`.
    func setUnsubscribeRequested(address: String, requested: Bool) throws {
        record("setUnsubscribeRequested") {
            if requested {
                unsubscribeRequested.insert(address.lowercased())
            } else {
                unsubscribeRequested.remove(address.lowercased())
            }
        }
    }

    /// See `MailService.unsubscribeRequestedSenders()`.
    ///
    /// - Returns: The senders, A to Z.
    func unsubscribeRequestedSenders() throws -> [String] {
        record("unsubscribeRequestedSenders") { unsubscribeRequested.sorted() }
    }

    /// See `MailService.inviteCard(messageID:)`.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: The card set with `setInviteCard`, if any.
    func inviteCard(messageID: UInt64) throws -> RimuUI.InviteCard? {
        try refuseRead("inviteCard")
        return record("inviteCard") { inviteCards[messageID] }
    }

    /// See `MailService.answerInvite(messageID:answer:undoSeconds:)`: queues an
    /// outbox entry to the organizer and marks the card answered, or throws `inviteError`.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - answer: The answer.
    ///   - undoSeconds: The undo-send delay.
    /// - Returns: The reply (outbox ids 950 and up).
    func answerInvite(messageID: UInt64, answer: RimuUI.InviteAnswer, undoSeconds: UInt32) throws -> RimuUI.InviteReply {
        try recordThrowing("answerInvite") {
            if let inviteError {
                throw inviteError
            }
            guard inviteCards[messageID] != nil else {
                throw RimuError.NotFound(message: "no invitation")
            }
            inviteAnswerLog.append((messageID, answer, undoSeconds))
            let id: Int64 = 950 + Int64(inviteAnswerLog.count)
            let entry: OutboxEntry = OutboxEntry(
                id: id, accountId: 1, fromAddress: "gleb@personal.example", subject: "Accepted", recipients: ["anna@example.com"],
                status: .queued, error: nil, attempts: 0, queuedAt: 1_700_000_000, notBefore: 1_700_000_000, lastAttempt: nil)
            outboxEntries.append((1, entry))
            inviteCards[messageID]?.state = .answered(answer)
            return RimuUI.InviteReply(outboxID: id, organizerName: inviteOrganizer, previous: invitePrevious)
        }
    }

    /// Make `undoInviteAnswer` throw.
    ///
    /// - Parameter error: The error, or `nil` to succeed again.
    func failInviteUndo(with error: Error?) {
        locked { inviteUndoError = error }
    }

    /// See `MailService.undoInviteAnswer(messageID:outboxID:previous:)`:
    /// takes the reply out of the Outbox and puts the card back as answered
    /// before, or unanswered.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - outboxID: The reply.
    ///   - previous: The answer to put back.
    /// - Returns: `false`, with nothing changed, once the reply is not queued any more.
    func undoInviteAnswer(messageID: UInt64, outboxID: Int64, previous: RimuUI.StoredInviteAnswer?) throws -> Bool {
        try recordThrowing("undoInviteAnswer") {
            if let inviteUndoError {
                throw inviteUndoError
            }
            guard let index = outboxEntries.firstIndex(where: { $0.entry.id == outboxID && $0.entry.status == .queued }) else {
                return false
            }
            outboxEntries.remove(at: index)
            cancelledSends.append(outboxID)
            inviteRestoreLog.append((messageID, previous))
            inviteCards[messageID]?.state = previous.map { .answered($0.answer) } ?? .unanswered
            return true
        }
    }

    /// See `MailService.inviteICS(messageID:)`.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: The bytes set with `setInviteICS`, if any.
    func inviteICS(messageID: UInt64) throws -> Data? {
        record("inviteICS") { inviteFiles[messageID] }
    }

    /// See `MailService.blockedSenders()`.
    ///
    /// - Returns: The blocked addresses, A to Z.
    func blockedSenders() throws -> [String] {
        try refuseRead("blockedSenders")
        return try recordThrowing("blockedSenders") {
            if let blockedSenderError {
                throw blockedSenderError
            }
            return blockedSenderSet.sorted()
        }
    }

    /// See `MailService.setSenderBlocked(address:blocked:)`: keeps each
    /// mailbox once, or throws `blockedSenderError`.
    func setSenderBlocked(address: String, blocked: Bool) throws {
        try recordThrowing("setSenderBlocked") {
            if let blockedSenderError {
                throw blockedSenderError
            }
            let listed: Bool = blockedSenderSet.contains { SenderAddresses.same($0, address) }
            if blocked, !listed {
                blockedSenderSet.append(address)
            } else if !blocked {
                blockedSenderSet.removeAll { SenderAddresses.same($0, address) }
            }
        }
    }

    /// See `MailService.spam(mailboxId:messageId:)`: moves the message into
    /// its account's Spam folder.
    ///
    /// - Returns: The action id.
    func spam(mailboxId: Int64, messageId: UInt64) throws -> Int64 {
        try recordThrowing("spam") { try moveToKind(.junk, mailboxId: mailboxId, messageIDs: [messageId])[0] }
    }

    /// See `MailService.notSpam(mailboxId:messageId:)`: moves the message
    /// into its account's Inbox.
    ///
    /// - Returns: The action id.
    func notSpam(mailboxId: Int64, messageId: UInt64) throws -> Int64 {
        try recordThrowing("notSpam") { try moveToKind(.inbox, mailboxId: mailboxId, messageIDs: [messageId])[0] }
    }

    /// See `MailService.spamThread(mailboxId:threadId:)`.
    ///
    /// - Returns: One action id per message moved.
    func spamThread(mailboxId: Int64, threadId: Int64) throws -> [Int64] {
        try recordThrowing("spamThread") {
            try moveToKind(.junk, mailboxId: mailboxId, messageIDs: threadIDs(in: mailboxId, threadId: threadId))
        }
    }

    /// See `MailService.notSpamThread(mailboxId:threadId:)`.
    ///
    /// - Returns: One action id per message moved.
    func notSpamThread(mailboxId: Int64, threadId: Int64) throws -> [Int64] {
        try recordThrowing("notSpamThread") {
            try moveToKind(.inbox, mailboxId: mailboxId, messageIDs: threadIDs(in: mailboxId, threadId: threadId))
        }
    }

    /// Move messages from a mailbox into the mailbox of a kind in the same
    /// account; undo moves each back. Caller holds the lock.
    ///
    /// - Parameters:
    ///   - kind: The destination's kind (Spam or Inbox).
    ///   - mailboxId: The mailbox the messages are in.
    ///   - messageIDs: The messages.
    /// - Returns: One action id per message.
    /// - Throws: `actionError` when set; `RimuError.NotFound` when the account has no such mailbox.
    private func moveToKind(_ kind: MailboxKind, mailboxId: Int64, messageIDs: [UInt64]) throws -> [Int64] {
        if let actionError {
            throw actionError
        }
        let account: [MailboxInfo]? = mailboxList.values.first { $0.contains { $0.id == mailboxId } }
        guard let destinationId = account?.first(where: { $0.kind == kind })?.id else {
            throw RimuError.NotFound(message: "the account has no such mailbox")
        }
        return messageIDs.map { messageID in
            let index: Int = contents[mailboxId]?.firstIndex(of: messageID) ?? 0
            contents[mailboxId]?.removeAll { $0 == messageID }
            contents[destinationId, default: []].insert(messageID, at: 0)
            let actionID: Int64 = nextActionID
            nextActionID += 1
            undoActions[actionID] = { [unowned self] in
                contents[destinationId]?.removeAll { $0 == messageID }
                let count: Int = contents[mailboxId]?.count ?? 0
                contents[mailboxId]?.insert(messageID, at: min(index, count))
            }
            return actionID
        }
    }

    /// See `MailService.moveThreadTo(mailboxId:threadId:destinationId:)`:
    /// moves the thread's messages from one mailbox to the other (same
    /// account only); undo moves them back.
    ///
    /// - Returns: One action id per message moved.
    func moveThreadTo(mailboxId: Int64, threadId: Int64, destinationId: Int64) throws -> [Int64] {
        defer { locked { moveThreadHook }?() }
        return try recordThrowing("moveThreadTo") {
            let account: (Int64) -> Int64? = { id in
                self.mailboxList.first { $0.value.contains { $0.id == id } }?.key
            }
            guard account(mailboxId) == account(destinationId) else {
                throw RimuError.Invalid(message: "mailboxes of different accounts")
            }
            guard mailboxId != destinationId else {
                return []
            }
            return threadIDs(in: mailboxId, threadId: threadId).map { messageID in
                let index: Int = contents[mailboxId]?.firstIndex(of: messageID) ?? 0
                contents[mailboxId]?.remove(at: index)
                contents[destinationId, default: []].insert(messageID, at: 0)
                let actionID: Int64 = nextActionID
                nextActionID += 1
                undoActions[actionID] = { [unowned self] in
                    contents[destinationId]?.removeAll { $0 == messageID }
                    let count: Int = contents[mailboxId]?.count ?? 0
                    contents[mailboxId]?.insert(messageID, at: min(index, count))
                }
                return actionID
            }
        }
    }

    /// See `MailService.threadLabels(threadId:)`: the folders holding any
    /// message of the thread.
    ///
    /// - Returns: Their ids, lowest first.
    func threadLabels(threadId: Int64) throws -> [Int64] {
        callHold.passThrough()
        try refuseRead("threadLabels")
        return try recordThrowing("threadLabels") {
            mailboxList.values.joined()
                .filter { $0.kind == .folder && !threadIDs(in: $0.id, threadId: threadId).isEmpty }
                .map(\.id).sorted()
        }
    }

    /// See `MailService.addThreadLabel(mailboxId:threadId:labelId:)`: the
    /// thread's messages also appear in the label; undo takes them out.
    ///
    /// - Returns: One action id per message labelled.
    func addThreadLabel(mailboxId: Int64, threadId: Int64, labelId: Int64) throws -> [Int64] {
        try recordThrowing("addThreadLabel") {
            if let actionError {
                throw actionError
            }
            return threadIDs(in: mailboxId, threadId: threadId)
                .filter { !(contents[labelId] ?? []).contains($0) }
                .map { messageID in
                    contents[labelId, default: []].insert(messageID, at: 0)
                    let actionID: Int64 = nextActionID
                    nextActionID += 1
                    undoActions[actionID] = { [unowned self] in
                        contents[labelId]?.removeAll { $0 == messageID }
                    }
                    return actionID
                }
        }
    }

    /// See `MailService.removeThreadLabel(threadId:labelId:)`: the thread's
    /// messages leave the label only; undo puts them back.
    ///
    /// - Returns: One action id per message.
    func removeThreadLabel(threadId: Int64, labelId: Int64) throws -> [Int64] {
        try recordThrowing("removeThreadLabel") {
            if let actionError {
                throw actionError
            }
            return threadIDs(in: labelId, threadId: threadId).map { messageID in
                let index: Int = contents[labelId]?.firstIndex(of: messageID) ?? 0
                contents[labelId]?.remove(at: index)
                let actionID: Int64 = nextActionID
                nextActionID += 1
                undoActions[actionID] = { [unowned self] in
                    let count: Int = contents[labelId]?.count ?? 0
                    contents[labelId]?.insert(messageID, at: min(index, count))
                }
                return actionID
            }
        }
    }

    /// See `MailService.createMailbox(accountId:secret:name:)`: adds a
    /// folder with the next free id, or throws `createMailboxError`.
    ///
    /// - Returns: The new mailbox's id.
    func createMailbox(accountId: Int64, secret: String, name: String) throws -> Int64 {
        locked { createMailboxHook }?()
        return try recordThrowing("createMailbox") {
            if let createMailboxError {
                throw createMailboxError
            }
            let id: Int64 = (mailboxList.values.joined().map(\.id).max() ?? 0) + 1
            mailboxList[accountId, default: []]
                .append(MailboxInfo(id: id, accountId: accountId, name: name, kind: .folder, total: 0, unread: 0))
            contents[id] = []
            createdMailboxes.append(name)
            return id
        }
    }

    /// See `MailService.createMailboxIn(accountId:secret:parentId:name:)`:
    /// adds a folder named under its parent with "/", or throws `folderError`.
    ///
    /// - Returns: The new mailbox.
    func createMailboxIn(accountId: Int64, secret: String, parentId: Int64?, name: String) throws -> MailboxInfo {
        try recordThrowing("createMailboxIn") {
            folderCalls.append("create \(parentId.map(String.init) ?? "top") \(name)")
            if let folderError {
                throw folderError
            }
            let parentName: String? = parentId.flatMap { id in mailboxList.values.joined().first { $0.id == id }?.name }
            let full: String = parentName.map { "\($0)/\(name)" } ?? name
            let id: Int64 = (mailboxList.values.joined().map(\.id).max() ?? 0) + 1
            let created: MailboxInfo = MailboxInfo(id: id, accountId: accountId, name: full, kind: .folder, total: 0, unread: 0)
            mailboxList[accountId, default: []].append(created)
            contents[id] = []
            return created
        }
    }

    /// See `MailService.renameMailbox(accountId:secret:mailboxId:name:)`:
    /// renames the folder and moves the folders under it, or throws `folderError`.
    ///
    /// - Returns: The renamed mailbox.
    func renameMailbox(accountId: Int64, secret: String, mailboxId: Int64, name: String) throws -> MailboxInfo {
        try recordThrowing("renameMailbox") {
            folderCalls.append("rename \(mailboxId) \(name)")
            if let folderError {
                throw folderError
            }
            guard let old = mailboxList[accountId]?.first(where: { $0.id == mailboxId }) else {
                throw RimuError.NotFound(message: "no such folder")
            }
            let parent: String? = old.name.lastIndex(of: "/").map { String(old.name[..<$0]) }
            let renamed: String = parent.map { "\($0)/\(name)" } ?? name
            mailboxList[accountId] = mailboxList[accountId]?.map { mailbox in
                var mailbox: MailboxInfo = mailbox
                if mailbox.name == old.name {
                    mailbox.name = renamed
                } else if mailbox.name.hasPrefix(old.name + "/") {
                    mailbox.name = renamed + mailbox.name.dropFirst(old.name.count)
                }
                return mailbox
            }
            return mailboxList[accountId]?.first { $0.id == mailboxId } ?? old
        }
    }

    /// See `MailService.moveMailbox(accountId:secret:mailboxId:parent:)`:
    /// moves the folder and the folders under it, or throws `folderError`,
    /// or `MailboxExists` for a name that is taken there.
    ///
    /// - Returns: The moved mailbox.
    func moveMailbox(accountId: Int64, secret: String, mailboxId: Int64, parent: MoveParent) throws -> MailboxInfo {
        try recordThrowing("moveMailbox") {
            let parentName: String?
            switch parent {
            case .topLevel:
                folderCalls.append("move \(mailboxId) to the top")
                parentName = nil
            case .mailbox(let id):
                folderCalls.append("move \(mailboxId) into \(id)")
                parentName = mailboxList[accountId]?.first { $0.id == id }?.name
            case .named(let name):
                folderCalls.append("move \(mailboxId) into \(name)")
                parentName = name
            }
            if let folderError {
                throw folderError
            }
            guard let old = mailboxList[accountId]?.first(where: { $0.id == mailboxId }) else {
                throw RimuError.NotFound(message: "no such folder")
            }
            let delimiter: String = String(old.hierarchyDelimiter)
            let leaf: String = MailboxOrdering.leafName(of: old)
            let moved: String = parentName.map { $0 + delimiter + leaf } ?? leaf
            guard mailboxList[accountId]?.contains(where: { $0.name == moved }) != true else {
                throw RimuError.MailboxExists(message: "a folder with this name already exists here")
            }
            mailboxList[accountId] = mailboxList[accountId]?.map { mailbox in
                var mailbox: MailboxInfo = mailbox
                mailbox.name = SidebarFolderPaths.moved(
                    mailbox.name, from: old.name, to: moved, delimiter: old.hierarchyDelimiter)
                return mailbox
            }
            return mailboxList[accountId]?.first { $0.id == mailboxId } ?? old
        }
    }

    /// See `MailService.deleteMailbox(accountId:secret:mailboxId:approved:)`:
    /// removes the folder and the folders under it, or throws `folderError`;
    /// removes nothing when there is more than was approved, or another mailbox.
    ///
    /// - Returns: What came of it.
    func deleteMailbox(
        accountId: Int64, secret: String, mailboxId: Int64, approved: FolderDeleteSummary
    ) throws -> FolderDeletion {
        let before: (() -> Void)? = locked {
            defer { beforeNextDelete = nil }
            return beforeNextDelete
        }
        before?()
        return try recordThrowing("deleteMailbox") {
            folderCalls.append("delete \(mailboxId)")
            deleteApprovals.append(approved)
            if let folderError {
                throw folderError
            }
            let now: FolderDeleteSummary = try deleteSummary(of: mailboxId)
            let isApproved: Bool = now.folders.allSatisfy { folder in
                approved.folders.contains { $0.id == folder.id && ($0.uidValidity ?? folder.uidValidity) == folder.uidValidity }
            }
            guard isApproved, now.rules <= approved.rules,
                now.conversations == 0 || approved.conversations > 0
            else {
                return .moreThanApproved(now)
            }
            guard let old = mailboxList[accountId]?.first(where: { $0.id == mailboxId }) else {
                throw RimuError.NotFound(message: "no such folder")
            }
            let gone: [MailboxInfo] = mailboxList[accountId]?.filter {
                $0.name == old.name || $0.name.hasPrefix(old.name + "/")
            } ?? []
            mailboxList[accountId]?.removeAll { mailbox in gone.contains { $0.id == mailbox.id } }
            for mailbox in gone {
                contents[mailbox.id] = nil
            }
            return .deleted
        }
    }

    /// Delete a folder with all that is in it, as another device would.
    ///
    /// - Parameters:
    ///   - accountId: The account.
    ///   - mailboxId: The folder.
    /// - Throws: `folderError`, or `RimuError.NotFound`.
    func deleteElsewhere(accountId: Int64, mailboxId: Int64) throws {
        let all: FolderDeleteSummary = try mailboxDeleteSummary(mailboxId: mailboxId)
        _ = try deleteMailbox(accountId: accountId, secret: "pw", mailboxId: mailboxId, approved: all)
    }

    /// See `MailService.mailboxDeleteSummary(mailboxId:)`: the summary set in
    /// `deleteSummaries`, else the folder's messages and the folders under it, no rules.
    ///
    /// - Returns: The summary.
    func mailboxDeleteSummary(mailboxId: Int64) throws -> FolderDeleteSummary {
        callHold.passThrough()
        try refuseRead("mailboxDeleteSummary")
        return try recordThrowing("mailboxDeleteSummary") {
            try deleteSummary(of: mailboxId)
        }
    }

    /// What a delete of a folder takes now. Called with the lock held.
    ///
    /// - Parameter mailboxId: The folder.
    /// - Returns: The summary set in `deleteSummaries`, else one of the fake's own content.
    /// - Throws: `RimuError.NotFound` for an unknown folder.
    private func deleteSummary(of mailboxId: Int64) throws -> FolderDeleteSummary {
        if let summary = deleteSummaries[mailboxId] {
            return summary
        }
        guard let old = mailboxList.values.joined().first(where: { $0.id == mailboxId }) else {
            throw RimuError.NotFound(message: "no such folder")
        }
        let under: [MailboxInfo] = mailboxList.values.joined()
            .filter { $0.accountId == old.accountId && $0.name.hasPrefix(old.name + "/") }
        let folders: [Int64] = [mailboxId] + under.map(\.id)
        return FolderDeleteSummary(
            folders: folders.map { RimuUI.FolderToDelete(id: $0, uidValidity: uidValidities[$0] ?? 1) },
            conversations: UInt64(folders.reduce(0) { $0 + (contents[$1]?.count ?? 0) }),
            subfolders: under.map { String($0.name.split(separator: "/").last ?? "") }.sorted(), rules: 0)
    }

    /// See `MailService.trashThread(mailboxId:threadId:)`.
    ///
    /// - Returns: One action id per message moved.
    func trashThread(mailboxId: Int64, threadId: Int64) throws -> [Int64] {
        try recordThrowing("trashThread") {
            if let actionError {
                throw actionError
            }
            return try moveThread(mailboxId: mailboxId, threadId: threadId, to: .trash)
        }
    }

    /// See `MailService.setThreadRead(mailboxId:threadId:read:)`.
    ///
    /// - Returns: The ids of actions that changed something.
    func setThreadRead(mailboxId: Int64, threadId: Int64, read: Bool) throws -> [Int64] {
        if let error = locked({ actionError }) {
            throw error
        }
        return record("setThreadRead") {
            threadIDs(in: mailboxId, threadId: threadId).compactMap { id in
                changeFlag(id) { $0.isRead = read } read: { $0.isRead }
            }
        }
    }

    /// Make `undo` and `undoAll` throw, with nothing undone, or stop that.
    ///
    /// - Parameter error: The error, or `nil`.
    func failUndo(_ error: Error?) {
        locked { undoError = error }
    }

    /// Let one action be past undoing, as a move whose copy is not known yet.
    ///
    /// - Parameter actionID: The action.
    func forgetUndo(of actionID: Int64) {
        locked { _ = undoActions.removeValue(forKey: actionID) }
    }

    /// See `MailService.undoAll(actionIds:)`.
    ///
    /// - Returns: Whether every action was undone.
    func undoAll(actionIds: [Int64]) throws -> Bool {
        locked { undoAllHook }?()
        if let error = locked({ undoError }) {
            throw error
        }
        return record("undoAll") {
            undoAllCalls.append(actionIds)
            var all: Bool = true
            for id in actionIds.reversed() {
                if let revert = undoActions.removeValue(forKey: id) {
                    revert()
                } else {
                    all = false
                }
            }
            return all
        }
    }

    /// See `MailService.saveDraft(draftId:draft:)`.
    ///
    /// - Returns: The draft id (a new one the first time).
    func saveDraft(draftId: Int64?, draft: DraftInfo) throws -> Int64 {
        let delay: TimeInterval = locked { saveDelay }
        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        defer { pass("saveDraft", .after) }
        pass("saveDraft", .before)
        let saved: Int64 = try recordThrowing("saveDraft") {
            try refuseRemoved(draft.accountId)
            if let draftId, !removedAccounts.isEmpty, savedDrafts[draftId] == nil, leftDraftsByID[draftId] == nil {
                throw RimuError.NotFound(message: "no draft \(draftId)")
            }
            if let saveError {
                throw saveError
            }
            // One without an account becomes a new draft of this one.
            let isLeft: Bool = draftId.map { leftDraftsByID.removeValue(forKey: $0) != nil } ?? false
            let id: Int64 = (isLeft ? nil : draftId) ?? { nextDraftID += 1; return nextDraftID }()
            draftClock += 60
            savedDrafts[id] = (draft, draftClock)
            return id
        }
        // The draft is stored: only its id is late.
        let returnDelay: TimeInterval = locked { saveReturnDelay }
        if returnDelay > 0 {
            Thread.sleep(forTimeInterval: returnDelay)
        }
        return saved
    }

    /// See `MailService.drafts()`.
    ///
    /// - Returns: Saved drafts, most recently edited first.
    func drafts() throws -> [DraftEntry] {
        let delay: TimeInterval = locked { draftsDelay }
        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        let returnDelay: TimeInterval = locked { draftsReturnDelay }
        defer { pass("drafts", .after) }
        pass("drafts", .before)
        let read: [DraftEntry] = record("drafts") {
            savedDrafts
                .sorted { $0.value.updatedAt > $1.value.updatedAt }
                .map { id, saved in
                    DraftEntry(
                        id: id,
                        accountId: saved.draft.accountId,
                        to: saved.draft.to,
                        subject: saved.draft.subject,
                        preview: String(saved.draft.markdown.prefix(40)),
                        updatedAt: saved.updatedAt,
                        inReplyTo: saved.draft.inReplyTo,
                        // Unlocked lookup: `record` already holds the lock.
                        replyThreadId: saved.draft.inReplyTo.flatMap { messagesByID[$0]?.threadId },
                        forwardOf: forwardLinks[id],
                        forwardThreadId: forwardLinks[id].flatMap { messagesByID[$0]?.threadId }
                    )
                }
        }
        if returnDelay > 0 {
            Thread.sleep(forTimeInterval: returnDelay)
        }
        return read
    }

    /// Make archive, trash, star and read changes throw (or succeed again with `nil`).
    ///
    /// - Parameter error: The error.
    func failActions(with error: Error?) {
        locked { actionError = error }
    }

    /// Make only `archiveThread` throw, or stop that.
    ///
    /// - Parameter error: The error; `nil` to archive again.
    func failArchive(with error: Error?) {
        locked { archiveError = error }
    }

    /// See `MailService.draftForMessage(messageId:)`.
    ///
    /// - Returns: The draft set with `setDraft(_:for:)`, else `nil`.
    func draftForMessage(messageId: UInt64) throws -> Int64? {
        try recordThrowing("draftForMessage") {
            draftRequests.append(messageId)
            return draftsForMessages[messageId]
        }
    }

    /// Make `draftForMessage` answer a saved draft for a message.
    ///
    /// - Parameters:
    ///   - draftID: The saved draft.
    ///   - messageID: The message.
    func setDraft(_ draftID: Int64, for messageID: UInt64) {
        locked { draftsForMessages[messageID] = draftID }
    }

    /// See `MailService.loadDraft(draftId:)`.
    ///
    /// - Returns: The saved draft.
    func loadDraft(draftId: Int64) throws -> DraftInfo {
        defer { pass("loadDraft", .after) }
        let read: DraftInfo = try recordThrowing("loadDraft") {
            guard let saved = savedDrafts[draftId] else {
                throw RimuError.NotFound(message: "no draft \(draftId)")
            }
            openedDrafts.insert(draftId)
            return saved.draft
        }
        let delay: TimeInterval = locked { loadDelay }
        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        return read
    }

    /// See `MailService.setDraftForwardOf(draftId:messageId:)`: the link
    /// survives later saves, as in the core.
    ///
    /// - Parameters:
    ///   - draftId: The saved draft.
    ///   - messageId: The forwarded message, or `nil` to clear the link.
    /// - Throws: `RimuError.NotFound` when the draft does not exist.
    func setDraftForwardOf(draftId: Int64, messageId: UInt64?) throws {
        try recordThrowing("setDraftForwardOf") {
            if let forwardLinkError {
                throw forwardLinkError
            }
            guard savedDrafts[draftId] != nil else {
                throw RimuError.NotFound(message: "no draft \(draftId)")
            }
            forwardLinks[draftId] = messageId
        }
    }

    /// Make `setDraftForwardOf` throw (or succeed again with `nil`).
    ///
    /// - Parameter error: The error.
    func failForwardLink(with error: Error?) {
        locked { forwardLinkError = error }
    }

    /// Make `deleteDraft` throw (or succeed again with `nil`).
    ///
    /// - Parameter error: The error.
    func failDelete(with error: Error?) {
        locked { deleteError = error }
    }

    /// Make `saveDraft` throw (or succeed again with `nil`).
    ///
    /// - Parameter error: The error.
    func failSave(with error: Error?) {
        locked { saveError = error }
    }

    /// The forward link of a saved draft, for assertions.
    ///
    /// - Parameter id: The draft id.
    /// - Returns: The forwarded message, or `nil`.
    func forwardLink(of id: Int64) -> UInt64? {
        locked { forwardLinks[id] }
    }

    /// See `MailService.draftIsCancelledMessage(draftId:)`: a draft out
    /// of the Outbox that still holds what it came out with.
    ///
    /// - Returns: Whether it is such a draft.
    func draftIsCancelledMessage(draftId: Int64) throws -> Bool {
        try locked {
            if let cancelledLookupError, cancelledLookupFailsOnly == nil || cancelledLookupFailsOnly == draftId {
                throw cancelledLookupError
            }
            return cancelledDrafts[draftId] != nil && cancelledDrafts[draftId] == savedDrafts[draftId]?.draft
        }
    }

    /// Make a draft that came out of the Outbox an ordinary one, as the
    /// core does when it is saved with other content.
    ///
    /// - Parameter id: The draft id.
    func forgetCancelled(_ id: Int64) {
        locked { cancelledDrafts[id] = nil }
    }

    /// See `MailService.deleteDraft(draftId:)`.
    ///
    /// - Returns: Whether it existed.
    func deleteDraft(draftId: Int64) throws -> Bool {
        try recordThrowing("deleteDraft") {
            if let deleteError {
                throw deleteError
            }
            forwardLinks[draftId] = nil
            let wasLeft: Bool = leftDraftsByID.removeValue(forKey: draftId) != nil
            return savedDrafts.removeValue(forKey: draftId) != nil || wasLeft
        }
    }

    /// A saved draft, for assertions.
    ///
    /// - Parameter id: The draft id.
    /// - Returns: The draft, or `nil`.
    func savedDraft(_ id: Int64) -> DraftInfo? {
        locked { savedDrafts[id]?.draft }
    }

    /// The number of saved drafts.
    var savedDraftCount: Int {
        locked { savedDrafts.count }
    }

    /// Add new messages at the top of a mailbox (newest first), as arriving mail.
    ///
    /// - Parameters:
    ///   - ids: Message ids, newest first.
    ///   - mailboxID: The mailbox.
    ///   - read: Whether they are read.
    ///   - from: The sender's address, if not the default.
    func receive(_ ids: [UInt64], in mailboxID: Int64, read: Bool = false, from: String? = nil) {
        locked {
            for id in ids.reversed() {
                var row: MessageRow = Self.row(id: id, read: read)
                if let from {
                    row.fromEmail = from
                    row.fromName = nil
                }
                messagesByID[id] = row
                contents[mailboxID, default: []].insert(id, at: 0)
            }
        }
    }

    /// Change a stored message in place (its date, sender, preview…).
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - change: The change.
    func updateMessage(_ id: UInt64, _ change: (inout MessageRow) -> Void) {
        locked {
            if var row = messagesByID[id] {
                change(&row)
                messagesByID[id] = row
            }
        }
    }

    /// Delete a stored message from every mailbox.
    ///
    /// - Parameter id: The message.
    func purgeMessage(_ id: UInt64) {
        locked {
            messagesByID[id] = nil
            for mailbox in contents.keys {
                contents[mailbox]?.removeAll { $0 == id }
            }
        }
    }

    /// Put messages in one conversation.
    ///
    /// - Parameters:
    ///   - ids: The messages.
    ///   - threadId: The thread.
    func setThread(_ ids: [UInt64], threadId: Int64) {
        locked {
            for id in ids {
                messagesByID[id]?.threadId = threadId
            }
        }
    }

    /// Record an outside step (the test's Keychain writer) in `calls`.
    ///
    /// - Parameter name: The step.
    func note(_ name: String) {
        locked { callLog.append(name) }
    }

    /// Make `checkLogin` throw.
    ///
    /// - Parameter error: The error, or `nil` to accept.
    func failLogin(with error: Error?) {
        locked { loginError = error }
    }

    /// Make `addAccount` throw, changing nothing.
    ///
    /// - Parameter error: The error, or `nil` to accept.
    func failAddAccount(with error: Error?) {
        locked { addAccountError = error }
    }

    /// The core's guess for an outlook.com address.
    static let outlookServerInfo: ServerInfo = ServerInfo(
        imapHost: "outlook.office365.com", imapPort: 993, smtpHost: "smtp-mail.outlook.com", smtpPort: 587,
        imapSecurity: .tls)

    /// Gmail's servers, as `googleServers()` returns them.
    static let googleServerInfo: ServerInfo = ServerInfo(
        imapHost: "imap.gmail.com", imapPort: 993, smtpHost: "smtp.gmail.com", smtpPort: 465, imapSecurity: .tls)

    /// See `MailService.googleServers()`.
    ///
    /// - Returns: Gmail's servers.
    func googleServers() -> ServerInfo {
        record("googleServers") { Self.googleServerInfo }
    }

    /// See `MailService.mailHostedByGoogle(email:)`; fake, no lookup.
    ///
    /// - Returns: Whether the address's domain is in `googleHostedDomains`.
    func mailHostedByGoogle(email: String) -> Bool {
        record("mailHostedByGoogle") {
            hostingLookups.append(email)
            let domain: String = email.split(separator: "@").last.map { $0.lowercased() } ?? ""
            return googleDomains.contains(domain)
        }
    }

    /// Set the domains whose mail `mailHostedByGoogle` says is Google's.
    ///
    /// - Parameter domains: The domains, lower case.
    func setGoogleMailDomains(_ domains: Set<String>) {
        locked { googleDomains = domains }
    }

    /// The addresses `mailHostedByGoogle` was asked about, in order.
    var hostingLookupAddresses: [String] {
        locked { hostingLookups }
    }

    /// See `MailService.guessServers(email:)`.
    ///
    /// - Returns: `imap.`/`smtp.` + the domain, Gmail's for gmail.com.
    func guessServers(email: String) -> ServerInfo {
        record("guessServers") { Self.guess(for: email) }
    }

    /// The guess for an address.
    ///
    /// - Parameter email: The address.
    /// - Returns: `imap.`/`smtp.` + the domain, Gmail's for gmail.com and
    ///   Outlook's for Microsoft's own domains, as the core's guess.
    static func guess(for email: String) -> ServerInfo {
        let domain: String = email.split(separator: "@").last.map(String.init) ?? ""
        if domain == "gmail.com" {
            return googleServerInfo
        }
        if ["outlook.com", "hotmail.com", "live.com", "msn.com"].contains(domain.lowercased()) {
            return outlookServerInfo
        }
        return ServerInfo(
            imapHost: "imap.\(domain)", imapPort: 993, smtpHost: "smtp.\(domain)", smtpPort: 465, imapSecurity: .tls)
    }

    /// See `MailService.checkLogin(servers:email:secret:auth:)`; fake, no network.
    func checkLogin(servers: ServerInfo, username: String, secret: String, auth: AuthMethod) throws {
        try recordThrowing("checkLogin") {
            checkedUsernames.append(username)
            checkedServers.append(servers)
            receivedPasswords.append(secret)
            checkedAuth.append(auth)
            if let loginError {
                throw loginError
            }
        }
    }

    /// See `MailService.addAccount(email:username:displayName:servers:auth:)`.
    ///
    /// - Returns: The new or existing account id.
    func addAccount(email: String, username: String, displayName: String, servers: ServerInfo, auth: AuthMethod) throws -> Int64 {
        try recordThrowing("addAccount") {
            if let addAccountError {
                throw addAccountError
            }
            addedServers.append(servers)
            addedUsernames.append(username)
            let login: String = username.isEmpty ? email : username
            if let existing = accountList.firstIndex(where: { $0.email == email }) {
                accountList[existing].displayName = displayName
                accountList[existing].auth = auth
                accountList[existing].username = login
                accountList[existing].canSync = true
                return accountList[existing].id
            }
            // As the store: an id is never issued twice, also after its account was removed.
            let id: Int64 = ((accountList.map(\.id) + removedAccounts).max() ?? 0) + 1
            accountList.append(
                AccountInfo(
                    id: id, email: email, username: login, displayName: displayName, signature: "", canSync: true,
                    auth: auth, usesLabels: email.hasSuffix("@gmail.com"), addresses: []))
            return id
        }
    }

    /// See `MailService.setObserver(observer:)`.
    func setObserver(observer: CoreObserver?) {
        record("setObserver") { self.observer = observer }
    }

    /// See `MailService.startPush(accountId:secret:)`; fake, no network.
    func startPush(accountId: Int64, secret: String) throws {
        record("startPush") {
            receivedPasswords.append(secret)
            pushing.insert(accountId)
        }
    }

    /// See `MailService.googleSignInAvailable()`.
    ///
    /// - Returns: `googleAvailable`.
    func googleSignInAvailable() -> Bool {
        record("googleSignInAvailable") { googleAvailable }
    }

    /// See `MailService.signInWithGoogle(loginHint:opener:)`; fake, no browser.
    ///
    /// Opens `signInURL` through the opener, waits `signInDelay` (outside the
    /// lock) and returns or throws the next scripted result.
    ///
    /// - Returns: The scripted refresh token.
    func signInWithGoogle(loginHint: String, opener: UrlOpener) throws -> String {
        let delay: TimeInterval = locked {
            callLog.append("signInWithGoogle")
            if Thread.isMainThread {
                mainThreadCalls += 1
            }
            signInHints.append(loginHint)
            return signInDelay
        }
        opener.openUrl(url: Self.signInURL)
        Thread.sleep(forTimeInterval: delay)
        return try locked {
            guard !signInResults.isEmpty else {
                throw RimuError.Login(message: "no scripted result")
            }
            return try signInResults.removeFirst().get()
        }
    }

    /// Script Google sign-in.
    ///
    /// - Parameters:
    ///   - results: Results in order (a token or an error).
    ///   - delay: Seconds each sign-in blocks.
    ///   - available: Whether sign-in is configured.
    func scriptGoogle(_ results: [Result<String, Error>], delay: TimeInterval = 0, available: Bool = true) {
        locked {
            signInResults = results
            signInDelay = delay
            googleAvailable = available
        }
    }

    /// See `MailService.microsoftServers()`.
    ///
    /// - Returns: Outlook's servers.
    func microsoftServers() -> ServerInfo {
        record("microsoftServers") { Self.outlookServerInfo }
    }

    /// See `MailService.microsoftSignInAvailable()`.
    ///
    /// - Returns: `microsoftAvailable`.
    func microsoftSignInAvailable() -> Bool {
        record("microsoftSignInAvailable") { microsoftAvailable }
    }

    /// See `MailService.signInWithMicrosoft(loginHint:opener:)`; fake, no browser.
    ///
    /// Opens `microsoftSignInURL` through the opener, waits the scripted
    /// delay (outside the lock) and returns or throws the next scripted result.
    ///
    /// - Returns: The scripted refresh token.
    func signInWithMicrosoft(loginHint: String, opener: UrlOpener) throws -> String {
        let delay: TimeInterval = locked {
            callLog.append("signInWithMicrosoft")
            if Thread.isMainThread {
                mainThreadCalls += 1
            }
            microsoftHints.append(loginHint)
            return microsoftDelay
        }
        opener.openUrl(url: Self.microsoftSignInURL)
        Thread.sleep(forTimeInterval: delay)
        return try locked {
            guard !microsoftResults.isEmpty else {
                throw RimuError.Login(message: "no scripted result")
            }
            return try microsoftResults.removeFirst().get()
        }
    }

    /// Script Microsoft sign-in.
    ///
    /// - Parameters:
    ///   - results: Results in order (a token or an error).
    ///   - delay: Seconds each sign-in blocks.
    ///   - available: Whether sign-in is configured.
    func scriptMicrosoft(_ results: [Result<String, Error>], delay: TimeInterval = 0, available: Bool = true) {
        locked {
            microsoftResults = results
            microsoftDelay = delay
            microsoftAvailable = available
        }
    }

    /// See `MailService.rotatedSecret(secret:)`.
    ///
    /// - Returns: The scripted replacement of the secret, if any.
    func rotatedSecret(secret: String) -> String? {
        record("rotatedSecret") { rotations[secret] }
    }

    /// Script the provider replacing a refresh token.
    ///
    /// - Parameters:
    ///   - secret: The token the app holds.
    ///   - newer: Its replacement, or `nil` for none.
    func rotate(_ secret: String, to newer: String?) {
        locked { rotations[secret] = newer }
    }

    /// See `MailService.storageStats()`.
    ///
    /// - Returns: The scripted statistics (all zero unless set).
    func storageStats() throws -> StorageStats {
        record("storageStats") { stats }
    }

    /// See `MailService.messageCounts()`.
    ///
    /// - Returns: The counts of the scripted statistics.
    func messageCounts() throws -> MessageCounts {
        record("messageCounts") { MessageCounts(messages: stats.messages, unindexed: stats.unindexed) }
    }

    /// See `MailService.logoDomain(email:)`: the lower-cased domain, `nil`
    /// for gmail.com (a personal provider) and for addresses without one.
    ///
    /// - Parameter email: The address.
    /// - Returns: The domain, or `nil`.
    func logoDomain(email: String) -> String? {
        guard let at = email.lastIndex(of: "@") else {
            return nil
        }
        let domain: String = String(email[email.index(after: at)...]).lowercased()
        return domain.isEmpty || domain == "gmail.com" ? nil : domain
    }

    /// See `MailService.isSenderVerified(messageID:)`; records the call.
    ///
    /// - Parameter messageID: The message.
    /// - Returns: `true` unless `setSenderUnverified` named the message.
    func isSenderVerified(messageID: UInt64) throws -> Bool {
        record("isSenderVerified") { !unverifiedSenders.contains(messageID) }
    }

    /// Script a message whose sender nobody vouches for.
    ///
    /// - Parameter messageID: The message.
    func setSenderUnverified(_ messageID: UInt64) {
        locked { _ = unverifiedSenders.insert(messageID) }
    }

    /// See `MailService.senderLogo(domain:)`.
    ///
    /// - Parameter domain: The domain.
    /// - Returns: What `setCachedLogo` set, else nothing cached and a lookup due.
    func senderLogo(domain: String) throws -> SenderLogoState {
        record("senderLogo") { cachedLogos[domain] ?? SenderLogoState(logo: nil, needsFetch: true) }
    }

    /// See `MailService.fetchSenderLogo(domain:skipBimi:)`; records the call.
    ///
    /// - Parameters:
    ///   - domain: The domain.
    ///   - skipBimi: Whether BIMI is skipped.
    /// - Returns: What `setFoundLogo` set for that pair, else `nil`.
    func fetchSenderLogo(domain: String, skipBimi: Bool) throws -> SenderLogo? {
        record("fetchSenderLogo") {
            logoFetches.append((domain, skipBimi))
            return foundLogos[domain]?[skipBimi]
        }
    }

    /// See `MailService.refreshTrackerList()`; records the call.
    ///
    /// - Returns: The next outcome scripted with `setTrackerListRefreshes`,
    ///   repeating the last one; not configured when none is scripted.
    func refreshTrackerList() -> TrackerListRefresh {
        record("refreshTrackerList") {
            trackerListRefreshes.count > 1
                ? trackerListRefreshes.removeFirst() : (trackerListRefreshes.first ?? .notConfigured)
        }
    }

    /// See `MailService.embedStep(maxMessages:)`: takes up to `maxMessages`
    /// off the scripted backlog, nothing while yielding is scripted.
    ///
    /// - Parameter maxMessages: The most messages to index.
    /// - Returns: What was indexed and what is left.
    /// - Throws: The error set with `setEmbedError`.
    func embedStep(maxMessages: UInt32) throws -> EmbedProgress {
        try recordThrowing("embedStep") {
            embedStepSizes.append(maxMessages)
            if let embedError {
                throw embedError
            }
            let embedded: UInt64 = embedYields ? 0 : min(UInt64(maxMessages), meaningBacklog.remaining)
            meaningBacklog.remaining -= embedded
            return EmbedProgress(embedded: embedded, remaining: meaningBacklog.remaining, indexed: meaningBacklog.indexed)
        }
    }

    /// See `MailService.recognizeScansStep(recognizer:maxFiles:)`: hands over
    /// the scripted files; one answered with `tryAgain` stays the first.
    ///
    /// - Parameters:
    ///   - recognizer: Reads the files.
    ///   - maxFiles: The most files to hand over.
    /// - Returns: What was handed over and what is left.
    /// - Throws: The error set with `setScans`.
    func recognizeScansStep(recognizer: any TextRecognizer, maxFiles: UInt32) throws -> ScanProgress {
        let files: [ScannedFile] = try recordThrowing("recognizeScansStep") {
            if let scanError {
                throw scanError
            }
            return Array(scansToRead.prefix(Int(maxFiles)))
        }
        var read: UInt64 = 0
        var isInterrupted: Bool = false
        for file in files where !isInterrupted {
            let answer: RecognizedText = recognizer.recognizeText(file: file)
            locked {
                scanAnswers.append(answer)
                if answer == .tryAgain {
                    isInterrupted = true
                } else {
                    scansToRead.removeFirst()
                    read += 1
                }
            }
        }
        return ScanProgress(
            lookedAt: read, recognized: read, remaining: locked { UInt64(scansToRead.count) }, interrupted: isInterrupted)
    }

    /// Script what `recognizeScansStep` works through.
    ///
    /// - Parameters:
    ///   - files: The files that wait.
    ///   - error: What each step throws instead, if anything.
    func setScans(_ files: [ScannedFile], error: Error? = nil) {
        locked {
            scansToRead = files
            scanError = error
        }
    }

    /// What the recognizer answered so far.
    var answersToScans: [RecognizedText] {
        locked { scanAnswers }
    }

    /// The size the fake search model reports.
    static let searchModelBytes: UInt64 = 487_000_000

    /// See `MailService.searchModelReady()`.
    ///
    /// - Returns: The scripted state (complete unless `setSearchModelOnDisk(false)`).
    func searchModelReady() -> Bool {
        record("searchModelReady") { searchModelOnDisk }
    }

    /// See `MailService.searchModelSize()`.
    ///
    /// - Returns: 487 MB.
    func searchModelSize() -> UInt64 {
        Self.searchModelBytes
    }

    /// See `MailService.downloadSearchModel(progress:)`: reports the scripted
    /// steps, waits at the gate if one is set, then throws the scripted
    /// error, stops, or leaves the model complete.
    ///
    /// - Parameter progress: Called with each scripted step.
    /// - Returns: `.ready`, or `.stopped` when scripted or asked to stop.
    /// - Throws: The error set with `setSearchModelError`.
    func downloadSearchModel(progress: @escaping @Sendable (UInt64, UInt64) -> Void) throws -> SearchModelDownload {
        let (steps, gate): ([UInt64], DispatchSemaphore?) = record("downloadSearchModel") {
            searchModelDownloadCount += 1
            return (searchModelSteps, searchModelGate)
        }
        for step in steps {
            progress(step, Self.searchModelBytes)
        }
        gate?.wait()
        return try locked {
            if let searchModelError {
                throw searchModelError
            }
            if searchModelStops {
                searchModelStops = false
                return .stopped
            }
            searchModelOnDisk = true
            return .ready
        }
    }

    /// See `MailService.stopSearchModelDownload()`: a download held at the
    /// gate ends as stopped.
    func stopSearchModelDownload() {
        record("stopSearchModelDownload") {
            if searchModelGate != nil {
                searchModelStops = true
                searchModelGate?.signal()
            }
        }
    }

    /// See `MailService.setSearchByMeaning(enabled:)`.
    ///
    /// - Parameter enabled: Whether the user wants it.
    /// - Returns: Whether it is on: only with the model on disk.
    func setSearchByMeaning(enabled: Bool) -> Bool {
        record("setSearchByMeaning(\(enabled))") {
            searchByMeaningOn = enabled && searchModelOnDisk
            return searchByMeaningOn
        }
    }

    /// See `MailService.searchByMeaning()`.
    ///
    /// - Returns: Whether the fake core searches by meaning.
    func searchByMeaning() -> Bool {
        locked { searchByMeaningOn }
    }

    /// Script whether the search model is on disk.
    ///
    /// - Parameter onDisk: Whether it is complete.
    func setSearchModelOnDisk(_ onDisk: Bool) {
        locked { searchModelOnDisk = onDisk }
    }

    /// Script the progress a download reports and how it ends.
    ///
    /// - Parameters:
    ///   - steps: Bytes on disk at each progress call.
    ///   - error: The error to throw at the end, if any.
    ///   - gate: A semaphore the download waits on after its progress, if any.
    func setSearchModelDownload(steps: [UInt64], error: Error? = nil, gate: DispatchSemaphore? = nil) {
        locked {
            searchModelSteps = steps
            searchModelError = error
            searchModelGate = gate
        }
    }

    /// How many downloads were started.
    var searchModelDownloads: Int {
        locked { searchModelDownloadCount }
    }

    /// Script the backlog `embedStep` works through.
    ///
    /// - Parameters:
    ///   - remaining: Messages waiting to be indexed for meaning.
    ///   - indexed: Messages in the search index.
    func setMeaningBacklog(remaining: UInt64, indexed: UInt64) {
        locked { meaningBacklog = (remaining, indexed) }
    }

    /// Make `embedStep` index nothing (a search goes first), or work again.
    ///
    /// - Parameter yields: Whether steps index nothing.
    func setEmbedYields(_ yields: Bool) {
        locked { embedYields = yields }
    }

    /// Make `embedStep` throw, or succeed again.
    ///
    /// - Parameter error: The error, or `nil`.
    func setEmbedError(_ error: Error?) {
        locked { embedError = error }
    }

    /// The `maxMessages` of each `embedStep` call so far.
    var embedSteps: [UInt32] {
        locked { embedStepSizes }
    }

    /// Messages still waiting in the scripted backlog.
    var meaningRemaining: UInt64 {
        locked { meaningBacklog.remaining }
    }

    /// See `MailService.trackerListInfo()`.
    ///
    /// - Returns: A bundled list of 20 trackers, never checked.
    func trackerListInfo() throws -> TrackerListInfo {
        record("trackerListInfo") {
            TrackerListInfo(
                entries: 20, patterns: 79, revision: 2_026_120_100, source: .bundled, updatedAt: 1_796_083_200,
                checkedAt: nil, lastFailure: nil, hasAddress: false)
        }
    }

    /// Script what `refreshTrackerList()` returns, in turn.
    ///
    /// - Parameter outcomes: The outcomes; the last one repeats.
    func setTrackerListRefreshes(_ outcomes: [TrackerListRefresh]) {
        locked { trackerListRefreshes = outcomes }
    }

    /// See `MailService.storeSenderLogo(domain:mime:bytes:)`: caches it as fresh.
    ///
    /// - Parameters:
    ///   - domain: The domain.
    ///   - mime: The image type.
    ///   - bytes: The image.
    func storeSenderLogo(domain: String, mime: String, bytes: Data) throws {
        record("storeSenderLogo") {
            let source: SenderLogoSource = mime == "image/svg+xml" ? .bimi : .favicon
            cachedLogos[domain] = SenderLogoState(
                logo: SenderLogo(domain: domain, mime: mime, bytes: bytes, source: source), needsFetch: false)
        }
    }

    /// Script what `senderLogo(domain:)` answers for a domain.
    ///
    /// - Parameters:
    ///   - state: The cached state.
    ///   - domain: The domain.
    func setCachedLogo(_ state: SenderLogoState, for domain: String) {
        locked { cachedLogos[domain] = state }
    }

    /// Script what a network lookup finds for a domain.
    ///
    /// - Parameters:
    ///   - logo: The logo, or `nil` for none.
    ///   - domain: The domain.
    ///   - skipBimi: For lookups with or without BIMI.
    func setFoundLogo(_ logo: SenderLogo?, for domain: String, skipBimi: Bool = false) {
        locked { foundLogos[domain, default: [:]][skipBimi] = logo }
    }

    /// The `fetchSenderLogo` calls so far.
    var senderLogoFetches: [(domain: String, skipBimi: Bool)] {
        locked { logoFetches }
    }

    /// See `MailService.accountServers(accountId:)`.
    ///
    /// - Parameter accountId: The account.
    /// - Returns: The servers set with `setAccountServers`, else `nil`.
    func accountServers(accountId: Int64) throws -> ServerInfo? {
        record("accountServers") { servers[accountId] }
    }

    /// Set the servers `accountServers` returns for an account.
    ///
    /// - Parameters:
    ///   - info: The servers.
    ///   - accountID: The account.
    func setAccountServers(_ info: ServerInfo, for accountID: Int64) {
        locked { servers[accountID] = info }
    }

    /// Set what `storageStats` returns.
    ///
    /// - Parameter stats: The statistics.
    func setStorageStats(_ stats: StorageStats) {
        locked { self.stats = stats }
    }

    /// Set the summary the next `sync` of an account returns.
    ///
    /// - Parameters:
    ///   - summary: The summary.
    ///   - accountID: The account.
    func setSyncSummary(_ summary: SyncSummary, for accountID: Int64) {
        locked { syncSummaries[accountID] = summary }
    }

    /// See `MailService.latestMessageId()`.
    ///
    /// - Returns: The highest id stored (ids are given in storage order by the tests).
    func latestMessageId() throws -> UInt64 {
        record("latestMessageId") { messagesByID.keys.max() ?? 0 }
    }

    /// See `MailService.inboxMessagesAfter(accountId:afterMessageId:limit:)`.
    ///
    /// - Returns: The account's inbox rows with a higher id, highest first.
    func inboxMessagesAfter(accountId: Int64, afterMessageId: UInt64, limit: UInt32) throws -> [MessageRow] {
        record("inboxMessagesAfter") {
            let inboxes: [Int64] = (mailboxList[accountId] ?? []).filter { $0.kind == .inbox }.map(\.id)
            let ids: [UInt64] = inboxes.flatMap { contents[$0] ?? [] }.filter { $0 > afterMessageId }.sorted(by: >)
            return ids.prefix(Int(limit)).compactMap { id in row(id: id, in: mailboxContaining(id)) }
        }
    }

    /// See `MailService.stopPush(accountId:)`.
    func stopPush(accountId: Int64) {
        record("stopPush") { _ = pushing.remove(accountId) }
    }

    /// See `MailService.refreshPush(accountId:)`.
    func refreshPush(accountId: Int64) -> Bool {
        record("refreshPush") {
            refreshedPushes.append(accountId)
            return pushing.contains(accountId)
        }
    }

    // MARK: Helpers

    /// One row per thread, in list order: the first (newest) message of each
    /// thread, with the thread's count, any-unread and any-starred. Caller holds the lock.
    ///
    /// - Parameters:
    ///   - ids: Message ids in list order.
    ///   - mailbox: The mailbox each row names.
    /// - Returns: The rows.
    private func conversationRows(_ ids: [UInt64], mailbox: (UInt64) -> Int64?) -> [MessageRow] {
        var order: [Int64] = []
        var groups: [Int64: [MessageRow]] = [:]
        for id in ids {
            guard let message = messagesByID[id] else { continue }
            if groups[message.threadId] == nil {
                order.append(message.threadId)
            }
            groups[message.threadId, default: []].append(message)
        }
        return order.compactMap { thread in
            guard let members = groups[thread], var head = members.first else { return nil }
            head.mailboxId = mailbox(head.id)
            head.threadCount = UInt32(members.count)
            head.isRead = members.allSatisfy(\.isRead)
            head.isStarred = members.contains(where: \.isStarred)
            head.snoozedUntil = snoozes[thread]
            head.returnedAt = returnedThreads[thread]
            return head
        }
    }

    /// The messages of a thread in a mailbox. Caller holds the lock.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox.
    ///   - threadId: The thread.
    /// - Returns: The message ids.
    private func threadIDs(in mailboxId: Int64, threadId: Int64) -> [UInt64] {
        (contents[mailboxId] ?? []).filter { messagesByID[$0]?.threadId == threadId }
    }

    /// Move a thread's messages out of a mailbox. Caller holds the lock.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox.
    ///   - threadId: The thread.
    ///   - kind: The kind of mailbox they go to.
    /// - Returns: One action id per message.
    /// - Throws: When a message is missing.
    private func moveThread(mailboxId: Int64, threadId: Int64, to kind: MailboxKind) throws -> [Int64] {
        try threadIDs(in: mailboxId, threadId: threadId).map { try moveOut(mailboxId: mailboxId, messageId: $0, to: kind) }
    }

    /// The message ids a smart mailbox gathers. Caller holds the lock.
    ///
    /// - Parameter kind: The smart mailbox.
    /// - Returns: The ids, in mailbox order.
    private func smartIDs(_ kind: SmartMailbox) -> [UInt64] {
        let all: [MailboxInfo] = mailboxList.values.flatMap { $0 }.sorted { $0.id < $1.id }
        func ids(_ kinds: Set<MailboxKind>) -> [UInt64] {
            all.filter { kinds.contains($0.kind) }.flatMap { contents[$0.id] ?? [] }
        }
        switch kind {
        case .allInboxes: return ids([.inbox]).filter { id in messagesByID[id].map { snoozes[$0.threadId] == nil } ?? true }
        case .snoozed: return ids([.inbox]).filter { id in messagesByID[id].map { snoozes[$0.threadId] != nil } ?? false }
        case .starred: return all.flatMap { contents[$0.id] ?? [] }.filter { messagesByID[$0]?.isStarred == true }
        case .drafts: return ids([.drafts])
        case .sent: return ids([.sent])
        case .archive: return ids([.archive, .all])
        case .spam: return ids([.junk])
        case .trash: return ids([.trash])
        }
    }

    /// The first mailbox holding a message. Caller holds the lock.
    ///
    /// - Parameter id: The message.
    /// - Returns: The mailbox id, or `nil`.
    private func mailboxContaining(_ id: UInt64) -> Int64? {
        contents.keys.sorted().first { contents[$0]?.contains(id) == true }
    }

    /// The mailbox a search hit or a single row names. Caller holds the lock.
    ///
    /// - Parameter id: The message.
    /// - Returns: The mailbox id, or `nil` while the message's move waits for the server.
    private func confirmedMailbox(of id: UInt64) -> Int64? {
        unconfirmedIDs.contains(id) ? nil : mailboxContaining(id)
    }

    /// A message row naming its mailbox. Caller holds the lock.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - mailbox: The mailbox to name.
    /// - Returns: The row, or `nil` when unknown.
    private func row(id: UInt64, in mailbox: Int64?) -> MessageRow? {
        guard var row = messagesByID[id] else {
            return nil
        }
        row.mailboxId = mailbox
        return row
    }

    // MARK: Translation

    /// Whether the fake core can translate; tests switch it off for a build without the engine.
    var translationIsBuilt: Bool = true
    /// The languages mail can be translated into.
    var translationTargetCodes: [String] = ["de", "en", "fr", "ru"]
    /// The language of each message; a message without an entry has none.
    var languagesByMessage: [UInt64: String] = [:]
    /// The downloaded models, each as "from-to", with their sizes on disk.
    var installedTranslationModels: [String: UInt64] = [:]
    /// The download size of a model that is not installed.
    static let translationModelBytes: UInt64 = 31_000_000
    /// The progress steps the next translation download reports.
    var translationDownloadSteps: [UInt64] = [12_000_000]
    /// The error the next translation download throws, if any.
    var translationDownloadError: RimuError?
    /// Whether the next translation download ends stopped.
    var translationDownloadStops: Bool = false
    /// Holds a translation download until signalled, if set.
    var translationDownloadGate: DispatchSemaphore?
    /// The error the next translated render throws, if any.
    var translatedRenderError: RimuError?
    /// The translated renders made, each as message, source and target.
    private(set) var translatedRenders: [(UInt64, String, String)] = []

    /// See `TranslationService.translationBuilt()`.
    ///
    /// - Returns: `translationIsBuilt`.
    func translationBuilt() -> Bool {
        translationIsBuilt
    }

    /// See `TranslationService.translationTargets()`.
    ///
    /// - Returns: `translationTargetCodes`.
    func translationTargets() -> [String] {
        translationTargetCodes
    }

    /// See `TranslationService.messageLanguage(messageId:)`.
    ///
    /// - Parameter messageId: The message.
    /// - Returns: Its entry in `languagesByMessage`.
    func messageLanguage(messageId: UInt64) throws -> String? {
        record("messageLanguage") { languagesByMessage[messageId] }
    }

    /// The models a pair needs: one to or from English, else two through it.
    ///
    /// - Parameters:
    ///   - from: The source language.
    ///   - to: The target language.
    /// - Returns: The model keys, in order.
    private static func translationRoute(from: String, to: String) -> [String] {
        from == "en" || to == "en" ? ["\(from)-\(to)"] : ["\(from)-en", "en-\(to)"]
    }

    /// See `TranslationService.translationNeed(from:to:)`.
    ///
    /// - Parameters:
    ///   - from: The source language.
    ///   - to: The target language.
    /// - Returns: The models of the pair that are not installed, 31 MB each.
    /// - Throws: `RimuError.Invalid` for a language that is not a target.
    func translationNeed(from: String, to: String) throws -> TranslationNeed {
        try recordThrowing("translationNeed") {
            guard translationTargetCodes.contains(from), translationTargetCodes.contains(to), from != to else {
                throw RimuError.Invalid(message: "there is no translation from \(from) to \(to)")
            }
            let missing: [String] = Self.translationRoute(from: from, to: to).filter { installedTranslationModels[$0] == nil }
            return TranslationNeed(missing: missing, downloadBytes: UInt64(missing.count) * Self.translationModelBytes)
        }
    }

    /// See `TranslationService.downloadTranslationModels(from:to:progress:)`:
    /// reports the scripted steps, waits at the gate if one is set, then
    /// throws the scripted error, stops, or installs the pair's models.
    ///
    /// - Parameters:
    ///   - from: The source language.
    ///   - to: The target language.
    ///   - progress: Called with each scripted step.
    /// - Returns: `.ready`, or `.stopped` when scripted.
    /// - Throws: `translationDownloadError` when set.
    func downloadTranslationModels(
        from: String, to: String, progress: @escaping @Sendable (UInt64, UInt64) -> Void
    ) throws -> TranslationDownload {
        let (steps, gate): ([UInt64], DispatchSemaphore?) = record("downloadTranslationModels") {
            (translationDownloadSteps, translationDownloadGate)
        }
        for step in steps {
            progress(step, Self.translationModelBytes)
        }
        gate?.wait()
        return try locked {
            if let translationDownloadError {
                self.translationDownloadError = nil
                throw translationDownloadError
            }
            if translationDownloadStops {
                translationDownloadStops = false
                return .stopped
            }
            for key in Self.translationRoute(from: from, to: to) {
                installedTranslationModels[key] = Self.translationModelBytes
            }
            return .ready
        }
    }

    /// See `TranslationService.stopTranslationDownload()`: a download held
    /// at the gate ends stopped.
    func stopTranslationDownload() {
        let gate: DispatchSemaphore? = record("stopTranslationDownload") {
            translationDownloadStops = true
            return translationDownloadGate
        }
        gate?.signal()
    }

    /// See `TranslationService.translationModels()`.
    ///
    /// - Returns: `installedTranslationModels`, by key.
    func translationModels() -> [InstalledTranslationModel] {
        record("translationModels") {
            installedTranslationModels.keys.sorted().map { key in
                let parts: [Substring] = key.split(separator: "-")
                return InstalledTranslationModel(
                    from: String(parts[0]), to: String(parts[1]), bytes: installedTranslationModels[key] ?? 0)
            }
        }
    }

    /// See `TranslationService.removeTranslationModel(from:to:)`.
    ///
    /// - Parameters:
    ///   - from: The model's source language.
    ///   - to: The model's target language.
    func removeTranslationModel(from: String, to: String) throws {
        record("removeTranslationModel") { installedTranslationModels["\(from)-\(to)"] = nil }
    }

    /// See `TranslationService.renderMessageTranslated(messageId:allowRemote:terms:from:to:)`.
    ///
    /// - Parameters:
    ///   - messageId: The message.
    ///   - allowRemote: Whether remote content loads.
    ///   - terms: The words to mark.
    ///   - from: The source language.
    ///   - to: The target language.
    ///   - layout: The layout asked for.
    /// - Returns: The rendering in that layout with "[from>to]" before the body, and
    ///   the subject "Translated subject".
    /// - Throws: `translatedRenderError` when set; `RimuError.NotFound`
    ///   when a model of the pair is not installed.
    func renderMessageTranslated(
        messageId: UInt64, allowRemote: Bool, terms: [String], from: String, to: String, layout: MessageLayout
    ) throws -> TranslatedBody {
        var body: RenderedBody = try renderMessageLaidOut(
            messageId: messageId, allowRemote: allowRemote, terms: terms, layout: layout)
        try locked {
            if let translatedRenderError {
                throw translatedRenderError
            }
            guard Self.translationRoute(from: from, to: to).allSatisfy({ installedTranslationModels[$0] != nil }) else {
                throw RimuError.NotFound(message: "the \(from)-\(to) model is not downloaded")
            }
            translatedRenders.append((messageId, from, to))
        }
        body.document = "[\(from)>\(to)]" + body.document
        return TranslatedBody(body: body, subject: "Translated subject")
    }

    /// Make some reads fail, or none.
    ///
    /// - Parameters:
    ///   - calls: The methods: `rules`, `templates`, `savedSearches`,
    ///     `remoteSenders`, `blockedSenders`, `inviteCard`, `accounts`,
    ///     `threadLabels`, `mailboxDeleteSummary`, `plan` for the count of a
    ///     deletion, or any other method that throws and is recorded.
    ///   - error: What they throw.
    func failReads(of calls: Set<String>, with error: Error?) {
        locked {
            unreadable = calls
            readError = error
        }
    }

    /// Throw when a read is to fail (`failReads`).
    ///
    /// - Parameter call: The method.
    func refuseRead(_ call: String) throws {
        try locked {
            if let readError, unreadable.contains(call) {
                throw readError
            }
        }
    }

    /// Run `body` under the lock.
    ///
    /// - Parameter body: The work.
    /// - Returns: What `body` returned.
    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// Run `savedSearchesHook`, for the extension that answers `savedSearches`.
    func runSavedSearchesHook() {
        locked { savedSearchesHook }?()
    }

    /// Add a message that is in no mailbox, as one opened from a file is.
    ///
    /// - Parameter row: The message's row.
    func addLooseMessage(_ row: MessageRow) {
        locked { messagesByID[row.id] = row }
    }

    /// Whether the fake knows a message, in a mailbox or not.
    ///
    /// - Parameter id: The message id.
    /// - Returns: `true` when it does.
    func knowsMessage(_ id: UInt64) -> Bool {
        locked { messagesByID[id] != nil }
    }

    /// Record a call, then run it under the lock.
    ///
    /// - Parameters:
    ///   - name: The call name.
    ///   - body: The work.
    /// - Returns: What `body` returned.
    private func record<T>(_ name: String, _ body: () -> T) -> T {
        if !Thread.isMainThread {
            callHold.passThrough()
        }
        return locked {
            callLog.append(name)
            if Thread.isMainThread {
                mainThreadCalls += 1
            }
            return body()
        }
    }

    /// Record a throwing call, then run it under the lock.
    ///
    /// - Parameters:
    ///   - name: The call name.
    ///   - body: The work.
    /// - Returns: What `body` returned.
    /// - Throws: What `body` threw.
    private func recordThrowing<T>(_ name: String, _ body: () throws -> T) throws -> T {
        if !Thread.isMainThread {
            callHold.passThrough()
        }
        return try locked {
            callLog.append(name)
            if Thread.isMainThread {
                mainThreadCalls += 1
            }
            defer { noteState() }
            if let readError, unreadable.contains(name) {
                throw readError
            }
            return try body()
        }
    }

    // MARK: The program ends

    /// What the store holds at one moment.
    struct StoredState {
        /// The accounts.
        fileprivate let accounts: [AccountInfo]
        /// The mailboxes, by account.
        fileprivate let mailboxes: [Int64: [MailboxInfo]]
        /// The saved drafts, by id.
        fileprivate let saved: [Int64: (draft: DraftInfo, updatedAt: Int64)]
        /// The Outbox.
        fileprivate let outbox: [(account: Int64, entry: OutboxEntry)]
        /// The messages in it, by its ids.
        fileprivate let outboxDrafts: [Int64: DraftInfo]
        /// The drafts without an account, by id.
        fileprivate let left: [Int64: DraftInfo]
        /// The last draft id given.
        fileprivate let lastDraftID: Int64

        /// Everything of the user's in it, wherever it is.
        var messages: [DraftInfo] {
            saved.values.map(\.draft) + outbox.compactMap { outboxDrafts[$0.entry.id] } + left.values
        }

        /// The texts of the drafts without an account.
        var leftTexts: [String] {
            left.values.map(\.markdown)
        }
    }

    /// Note from here on every state the store is in, for programs that end there.
    func noteStates() {
        locked { states = [] }
        locked { noteState() }
    }

    /// The states noted, oldest first.
    var notedStates: [StoredState] {
        locked { states ?? [] }
    }

    /// Note the state after a call, when states are noted. Called with the lock held.
    private func noteState() {
        guard states != nil else {
            return
        }
        states?.append(
            StoredState(
                accounts: accountList, mailboxes: mailboxList, saved: savedDrafts, outbox: outboxEntries,
                outboxDrafts: outboxDrafts, left: leftDraftsByID, lastDraftID: nextDraftID))
    }

    /// The store as the next start of the app finds it.
    ///
    /// - Parameter state: How the program that ended left it.
    /// - Returns: A service over it.
    static func restarted(from state: StoredState) -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.locked {
            service.accountList = state.accounts
            service.mailboxList = state.mailboxes
            service.savedDrafts = state.saved
            service.outboxEntries = state.outbox
            service.outboxDrafts = state.outboxDrafts
            service.leftDraftsByID = state.left
            service.nextDraftID = state.lastDraftID
        }
        return service
    }

    /// Change a flag and register its undo. Caller holds the lock.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - change: The change.
    ///   - read: Reads the flag, to detect no-ops and to restore.
    /// - Returns: The action id, or `nil` when nothing changed.
    private func changeFlag(_ id: UInt64, _ change: (inout MessageRow) -> Void, read: (MessageRow) -> Bool) -> Int64? {
        guard var row = messagesByID[id] else {
            return nil
        }
        let before: MessageRow = row
        change(&row)
        guard read(row) != read(before) else {
            return nil
        }
        messagesByID[id] = row
        let actionID: Int64 = nextActionID
        nextActionID += 1
        undoActions[actionID] = { [unowned self] in messagesByID[id] = before }
        return actionID
    }

    /// Take a message out of a mailbox and register its undo. Caller holds the lock.
    ///
    /// - Parameters:
    ///   - mailboxId: The mailbox.
    ///   - messageId: The message.
    ///   - kind: The kind of mailbox it goes to.
    /// - Returns: The action id.
    /// - Throws: `RimuError.NotFound` when the message is not there.
    private func moveOut(mailboxId: Int64, messageId: UInt64, to kind: MailboxKind) throws -> Int64 {
        guard let index = contents[mailboxId]?.firstIndex(of: messageId) else {
            throw RimuError.NotFound(message: "message \(messageId) not in mailbox \(mailboxId)")
        }
        contents[mailboxId]?.remove(at: index)
        let actionID: Int64 = nextActionID
        nextActionID += 1
        let earlier: MailboxKind? = pendingMoves[messageId]
        let earlierMailbox: Int64? = pendingMailboxes[messageId]
        pendingMoves[messageId] = kind
        pendingMailboxes[messageId] = destination(of: kind, from: mailboxId)
        undoActions[actionID] = { [unowned self] in
            contents[mailboxId]?.insert(messageId, at: index)
            pendingMoves[messageId] = earlier
            pendingMailboxes[messageId] = earlierMailbox
        }
        return actionID
    }

    /// Where a move by kind puts mail, as the core finds it: Gmail's archive
    /// is All Mail. Caller holds the lock.
    ///
    /// - Parameters:
    ///   - kind: The kind.
    ///   - mailbox: A mailbox of the account.
    /// - Returns: The mailbox of that kind, or `nil` when the account has none.
    private func destination(of kind: MailboxKind, from mailbox: Int64) -> Int64? {
        let account: [MailboxInfo] = mailboxList.values.first { $0.contains { $0.id == mailbox } } ?? []
        let found: MailboxInfo? = account.first { $0.kind == kind } ?? (kind == .archive ? account.first { $0.kind == .all } : nil)
        return found?.id
    }

    /// Every mailbox holding a message, a move that waits for the server included.
    ///
    /// - Parameter id: The message.
    /// - Returns: The mailbox ids, lowest first.
    func places(of id: UInt64) -> [Int64] {
        locked { mailboxesHolding(id) }
    }

    /// Every mailbox holding a message, a move that waits for the server
    /// included. Caller holds the lock.
    ///
    /// - Parameter id: The message.
    /// - Returns: The mailbox ids, lowest first.
    private func mailboxesHolding(_ id: UInt64) -> [Int64] {
        let confirmed: [Int64] = contents.filter { $0.value.contains(id) }.map(\.key)
        return Set(confirmed + (pendingMailboxes[id].map { [$0] } ?? [])).sorted()
    }

    /// Slice a window out of an id list.
    ///
    /// - Parameters:
    ///   - ids: All ids.
    ///   - offset: Ids to skip.
    ///   - limit: Ids to return at most.
    /// - Returns: The window.
    private static func window<T>(_ ids: [T], offset: UInt32, limit: UInt32) -> [T] {
        let start: Int = min(Int(offset), ids.count)
        let end: Int = min(start + Int(limit), ids.count)
        return Array(ids[start..<end])
    }

    /// The undo-send delay each `send` was queued with, in order.
    var sentUndoSeconds: [UInt32] {
        locked { sentUndoSecondsLog }
    }

    // MARK: System search (Spotlight)

    /// A message for the system search feed.
    ///
    /// - Parameter id: The message id.
    /// - Returns: The message, with text that names the id.
    static func systemSearchMessage(_ id: UInt64) -> SystemSearchMessage {
        SystemSearchMessage(
            id: id, threadId: Int64(id), account: "me@example.com", date: 1_700_000_000 - Int64(id),
            subject: "Subject \(id)", from: [Person(name: "Sender \(id)", email: "sender\(id)@example.com")],
            recipients: [Person(name: nil, email: "me@example.com")], preview: "Preview \(id)", text: "Body \(id)")
    }

    /// Set the messages the feed hands out, the token and what is already listed.
    ///
    /// - Parameters:
    ///   - ids: Every message, newest first.
    ///   - listed: The ones the index already has.
    ///   - token: The stored token.
    func setSystemSearch(ids: [UInt64], listed: Set<UInt64> = [], token: String? = nil) {
        locked {
            systemSearchMessages = ids.map(Self.systemSearchMessage)
            systemSearchListedIDs = listed
            systemSearchTokenValue = token
        }
    }

    /// Note messages for removal from the index and take them out of the feed.
    ///
    /// - Parameter ids: The messages.
    func removeFromSystemSearch(_ ids: [UInt64]) {
        locked {
            systemSearchRemovedIDs += ids
            systemSearchListedIDs.subtract(ids)
            systemSearchMessages.removeAll { ids.contains($0.id) }
        }
    }

    /// Make the next `systemSearchBatch` throw.
    ///
    /// - Parameter error: The error.
    func failNextSystemSearchBatch(_ error: Error) {
        locked { systemSearchBatchError = error }
    }

    /// The ids the index took in, sorted.
    var systemSearchListed: [UInt64] {
        locked { systemSearchListedIDs.sorted() }
    }

    /// The ids still noted for removal.
    var systemSearchPendingRemovals: [UInt64] {
        locked { systemSearchRemovedIDs }
    }

    /// See `MailService.messageRow(messageId:)`.
    ///
    /// - Returns: The row naming its mailbox, or `nil` when unknown.
    func messageRow(messageId: UInt64) throws -> MessageRow? {
        locked { beforeMessageRowHook }?()
        if let error = locked({ messageRowError }) { throw error }
        let found: MessageRow? = record("messageRow") {
            mailboxContaining(messageId).flatMap { _ in row(id: messageId, in: confirmedMailbox(of: messageId)) }
        }
        locked { messageRowHook }?()
        return found
    }

    /// See `MailService.systemSearchToken()`.
    ///
    /// - Returns: The token.
    func systemSearchToken() throws -> String? {
        record("systemSearchToken") { systemSearchTokenValue }
    }

    /// See `MailService.resetSystemSearch(token:)`.
    ///
    /// - Parameter token: The new token.
    func resetSystemSearch(token: String?) throws {
        record("resetSystemSearch") {
            systemSearchTokenValue = token
            systemSearchListedIDs = []
            systemSearchRemovedIDs = []
        }
    }

    /// See `MailService.systemSearchBatch(limit:)`.
    ///
    /// - Returns: The first unlisted messages.
    func systemSearchBatch(limit: UInt32) throws -> [SystemSearchMessage] {
        try recordThrowing("systemSearchBatch") {
            if let error = systemSearchBatchError {
                systemSearchBatchError = nil
                throw error
            }
            return Array(systemSearchMessages.filter { !systemSearchListedIDs.contains($0.id) }.prefix(Int(limit)))
        }
    }

    /// See `MailService.markSystemSearchListed(messageIds:)`.
    ///
    /// - Parameter messageIds: The listed messages.
    func markSystemSearchListed(messageIds: [UInt64]) throws {
        record("markSystemSearchListed") { systemSearchListedIDs.formUnion(messageIds) }
    }

    /// See `MailService.systemSearchRemoved(limit:)`.
    ///
    /// - Returns: The first ids noted for removal.
    func systemSearchRemoved(limit: UInt32) throws -> [UInt64] {
        record("systemSearchRemoved") { Array(systemSearchRemovedIDs.prefix(Int(limit))) }
    }

    /// See `MailService.forgetSystemSearchRemoved(messageIds:)`.
    ///
    /// - Parameter messageIds: The dropped messages.
    func forgetSystemSearchRemoved(messageIds: [UInt64]) throws {
        record("forgetSystemSearchRemoved") { systemSearchRemovedIDs.removeAll { messageIds.contains($0) } }
    }
}
