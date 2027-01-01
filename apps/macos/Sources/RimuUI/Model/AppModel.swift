import AppKit
import Foundation
import Observation
import RimuCore

/// A request from the model to move keyboard focus; the view carries it out.
public enum FocusRequest: Equatable, Sendable {
    /// Put the cursor in the search field.
    case search
    /// Leave the search field and return focus to the message list.
    case list
}

/// The main window's state and the actions on it.
///
/// Owns the sidebar, list, reader, undo and sync models and coordinates them:
/// selecting a mailbox loads its rows, opening a row renders it and marks it
/// read, actions update the rows and offer undo. Every bridge call runs off
/// the main thread through `Background.run`.
@MainActor
@Observable
public final class AppModel {
    /// Debounce between typing and searching.
    public static let defaultSearchDebounce: Duration = .milliseconds(120)
    /// Time between scheduled sync rounds.
    public static let syncInterval: Duration = .seconds(300)
    /// Tooltip and notice for a message the core has no mailbox for (actions need one).
    public static let noMailboxForActions: String = "This message has no mailbox to act on."
    /// Notice for an undo of what the server has already been told.
    static let tooLateToUndo: String = "Too late to undo: the change already reached the server."
    /// Why list commands do nothing in a mail tab.
    public static let notInMailTab: String = "Not in a mail tab"
    /// Wait after a send before syncing, so the core's undo window has passed.
    public static let defaultSendSyncDelay: Duration = .seconds(6)

    /// Accounts and mailboxes.
    public let sidebar: SidebarModel
    /// The message list.
    public let list: MessageListModel
    /// The mailbox tab's reading pane.
    public let reader: ReaderModel
    /// The mail tabs and which tab is shown.
    public let tabs: TabsModel
    /// The commands given in the main window, while one is under way.
    @ObservationIgnored let commandOrder: CommandOrder = CommandOrder()
    /// Conversations open in windows of their own, and which has the keyboard.
    public let messageWindows: MessageWindowCenter
    /// The undo offer.
    public let undo: UndoModel
    /// Sync rounds and the status line.
    public let sync: SyncCoordinator
    /// Open compose drafts and their window requests.
    public let compose: ComposeCenter
    /// The outbox summary.
    public let outbox: OutboxModel
    /// When the user last marked a conversation read or unread, by its thread.
    @ObservationIgnored private var marked: [Int64: ContinuousClock.Instant] = [:]
    /// Storing that expanded messages are read (`markExpandedRead`): the last
    /// time, which is over once those before it are.
    @ObservationIgnored var markingExpanded: Task<Void, Error>?
    /// Live inbox updates per account.
    public let push: PushCoordinator
    /// Sending queued mail and applying queued actions between sync rounds.
    public let delivery: DeliveryCoordinator
    /// The command palette.
    public let palette: PaletteModel
    /// The account being added or fixed, while the onboarding window is open.
    public internal(set) var onboarding: OnboardingModel?
    /// The Move or Label picker, while it is open.
    public internal(set) var movePicker: MovePickerModel?
    /// The labels (mailbox ids) of the conversations shown, by thread, for
    /// the thread header's chips (Gmail accounts).
    public internal(set) var labelsByThread: [Int64: [Int64]] = [:]
    /// Bumped whenever labels may have changed, so thread headers load them again.
    public internal(set) var labelRevision: Int = 0
    /// Bumped each time the Activity window should open or come to the front.
    public internal(set) var activityWindowRequest: Int = 0
    /// The Activity log.
    public let activity: ActivityLog
    /// Set when the view should open the onboarding window; cleared by `onboardingWindowOpened()`.
    public internal(set) var wantsOnboardingWindow: Bool = false
    /// The first sync of a newly added account, for the banner and the "ready" state.
    public internal(set) var firstSync: FirstSyncState?
    /// Notification and dock preferences.
    public let notificationSettings: NotificationSettings
    /// Mode and list options.
    public let appearance: AppearanceSettings
    /// The messages shown as their original instead of darkened (this run only).
    public let originals: OriginalChoices = OriginalChoices()
    /// The open message source windows (Show Headers, Show Raw Message).
    public let sources: MessageSourceCenter = MessageSourceCenter()
    /// The messages opened from a file this run, by message id: the file's
    /// name, for the line under the subject (see `AppModel+MessageFiles`).
    public internal(set) var messageFileNames: [UInt64: String] = [:]
    /// The message each opened file was read into, by the file's path, so
    /// opening a file again shows its window.
    @ObservationIgnored var messageFileIDs: [String: UInt64] = [:]
    /// The requests to copy as Markdown: only the last one reaches the clipboard.
    @ObservationIgnored var markdownCopies: MarkdownCopies = MarkdownCopies()
    /// The messages shown simplified or as sent by their own button, over
    /// the Reading preference "Simplify emails" (this run only).
    public let simplified: SimplifiedChoices
    /// The colour themes and the selected one.
    public let themes: ThemeLibrary
    /// Company logos for sender avatars (memory cache over the core's).
    public let logos: SenderLogoStore
    /// What the Settings window shows.
    public let settings: SettingsModel
    /// Privacy preferences (automatic tracker list updates).
    public let privacy: PrivacySettings
    /// General preferences (the account for new mail, undo send, mail in Spotlight).
    public let general: GeneralSettings
    /// Reading preferences (the email font, the text size, simplified emails).
    public let reading: ReadingSettings
    /// The shortcut preset (Gmail, Apple Mail or Outlook keys).
    public let keymap: KeymapSettings
    /// The main window's columns (sidebar shown, widths).
    public let columns: MainColumns
    /// Keeps Spotlight in step with the stored mail.
    @ObservationIgnored public let spotlight: SpotlightCoordinator
    /// The senders whose remote content always loads (Settings › Remote content).
    public let remoteSenders: RemoteSendersModel
    /// The blocked senders (Settings › Rules, the row menu's sender line).
    public let blockedSenders: BlockedSendersModel
    /// What opened messages offer for leaving their mailing list, and the
    /// senders a request was sent to (the sender row's "Unsubscribe").
    public let unsubscribe: UnsubscribeModel
    /// The invitation cards of opened messages (the reader's calendar invitation card).
    public let invites: InviteModel
    /// Translation: the preferences, the model downloads and the downloaded languages.
    public let translation: TranslationModel
    /// The mail rules (Settings › Rules) and the open rule editor.
    public let rules: RulesModel
    /// The saved searches in the sidebar and the name being typed for one.
    public let savedSearches: SavedSearchesModel
    /// The message templates (Settings › Templates) and the open template editor.
    public let templates: TemplatesModel
    /// Goes up when the sidebar has to be on screen (a search is being saved into it).
    public internal(set) var sidebarRevealRequest: Int = 0
    /// The sidebar's name field for a new or renamed folder or label.
    public let folderEdit: FolderEditModel = FolderEditModel()
    /// A label or folder being dragged in the sidebar (see `AppModel+LabelDrag`).
    public let labelDrag: LabelDragModel = LabelDragModel()
    /// The open "Delete the folder …?" confirmation, if any (see `AppModel+Folders`).
    public internal(set) var folderDelete: FolderDeleteRequest?
    /// Notes that the search of encrypted mail was turned off until the core has that.
    @ObservationIgnored let pendingSearchOptOut: PendingSearchOptOut
    /// How often the main window was closed (`MailWindow`).
    private(set) var mainWindowClosings: Int = 0
    /// Whether the main window is open. It opens with the app.
    @ObservationIgnored private(set) var hasMainWindow: Bool = true
    /// Deleting for good: the open confirmation and what the shown Trash holds (see `AppModel+Deletion`).
    let deletion: DeletionModel = DeletionModel()
    /// The questions that are counted for and not on screen yet.
    @ObservationIgnored let questions: QuestionsAhead = QuestionsAhead()
    /// What a quit asks about a draft that is not saved (see `AppModel+Quit`).
    let quitQuestion: QuitQuestionModel = QuitQuestionModel()
    /// Development snapshots only: whether folder menus are enabled, whatever the connection.
    @ObservationIgnored var folderBlockForSnapshot: FolderChangeBlock??
    /// The dock badge.
    @ObservationIgnored public let badge: BadgeController
    /// New-mail notifications.
    @ObservationIgnored public let notifier: NewMailNotifier
    /// The system pieces (dock, notifications, activation).
    @ObservationIgnored let environment: AppEnvironment
    /// What the user chose in the main window so far.
    @ObservationIgnored var choices: UserChoices = UserChoices()

    /// The search field's text.
    public internal(set) var searchText: String = ""
    /// The caret in the search field (a UTF-16 offset), as the field editor reports it.
    public internal(set) var searchCaret: Int = 0
    /// The selection's length in the search field (0: just a caret).
    public internal(set) var searchSelectionLength: Int = 0
    /// Whether the search field has the keyboard (as AppKit reports it).
    public internal(set) var searchFieldFocused: Bool = false
    /// The search hint panel under the field.
    public internal(set) var searchHints: SearchHintPanel = SearchHintPanel()
    /// A caret the search field should move to (with a token so equal
    /// carets are applied again); set after a hint was chosen.
    public internal(set) var searchCaretRequest: SearchCaretRequest?
    /// The order of search results; back to relevance when the field is cleared.
    public internal(set) var searchSort: SearchResultsSort = .relevance
    /// Whether the Sort menu is open, and its highlighted row.
    public internal(set) var sortMenu: SortMenuState?
    /// The message list's right-click menu, while it is open.
    public internal(set) var rowMenu: RowMenuState?
    /// The open Snooze menu, if any (see `AppModel+Snooze`).
    public internal(set) var snoozePicker: SnoozePickerState?
    /// The frame (global) of the reading pane's Snooze button, as last laid out (kept when the
    /// bar is rebuilt for another conversation, whose bar reports the same place).
    @ObservationIgnored public var snoozeButtonFrame: CGRect?
    /// Waits for the next time a snoozed conversation returns or a scheduled message is due.
    @ObservationIgnored let dueTimer: DueTimer = DueTimer()
    /// Reads the field editor's caret while the search field is edited (set by the view).
    @ObservationIgnored public var searchCaretReader: (@MainActor () -> Int?)?
    /// People suggested for the `from:`/`to:`/`cc:` value being typed.
    @ObservationIgnored var hintPeople: [Person] = []
    /// The value `hintPeople` were fetched for.
    @ObservationIgnored var hintPeopleQuery: String?
    /// The pending people lookup.
    @ObservationIgnored var hintPeopleTask: Task<Void, Never>?
    /// The launch-and-daily tracker list checks (`startTrackerListSchedule`).
    @ObservationIgnored var trackerListTask: Task<Void, Never>?
    /// The background indexing for search by meaning (`startMeaningIndexing`).
    @ObservationIgnored var meaningTask: Task<Void, Never>?
    /// The files and templates each editor had failed to add when the app was
    /// asked to quit (`ComposeModel.failedAdditions`), until the quit is
    /// given up; `nil` while nobody asked.
    @ObservationIgnored var failuresBeforeQuit: [UUID: Int]?
    /// The start of what a quit had stopped before it was given up (`resumeAfterQuit`).
    @ObservationIgnored var resuming: Task<Void, Never>?
    /// The outbox ids of sent messages without a copy in Sent, since their
    /// file cannot be read, by account, that were logged (`logSync`). The
    /// store never uses an id twice.
    @ObservationIgnored var sentCopiesUnreadable: [Int64: Set<Int64>] = [:]
    /// The background reading of scans (`startReadingScans`).
    @ObservationIgnored var scanTask: Task<Void, Never>?
    /// Reads the text in scans.
    @ObservationIgnored lazy var scanRecognizer: SystemTextRecognizer = SystemTextRecognizer(power: environment.power)
    /// Messages indexed for meaning since the backlog was last empty.
    @ObservationIgnored var meaningPassCount: UInt64 = 0
    /// The core's tracker list facts (Settings › Remote content), once read
    /// (`loadTrackerListInfo`).
    public internal(set) var trackerList: TrackerListInfo?
    /// `mailto:` links that arrived while there was no account to write
    /// from; opened once there is one (`openPendingMailtoLinks`).
    @ObservationIgnored var pendingMailtoLinks: [MailtoLink] = []
    /// A short transient message (an action failed, undo came too late).
    public internal(set) var notice: String? {
        didSet {
            noticeSource = nil
            // Spoken for VoiceOver as it appears; nothing is drawn differently.
            if let notice, notice != oldValue {
                Announcer.say(notice)
            }
        }
    }
    /// The failure the notice shown now is about (`report(_:about:)`);
    /// `nil` for a notice that stays until it is dismissed or replaced.
    @ObservationIgnored private var noticeSource: UUID?
    /// A designed failure with a Retry (the Error toast), if one is shown.
    public internal(set) var errorToast: ErrorToast? {
        didSet {
            if let errorToast, errorToast != oldValue {
                Announcer.say(errorToast.message)
            }
        }
    }
    /// What the error toast's Retry repeats.
    @ObservationIgnored var errorRetry: (@MainActor () async -> Void)?
    /// The saved draft the error toast is about, for a toast about one
    /// ("Couldn't discard the draft"): it goes when that draft changes.
    @ObservationIgnored var errorToastDraft: Int64?
    /// What failed, for an error toast that goes when that is over (`withdrawErrorToast(about:)`).
    @ObservationIgnored var errorToastSource: UUID?
    /// Shows the toast about an Undo that was given up, once no undo bar is
    /// in its place (`tellLostUndos`); tests await it.
    @ObservationIgnored var lostUndoToast: Task<Void, Never>?
    /// Locally saved drafts, most recently edited first (listed under Drafts).
    public internal(set) var drafts: [DraftEntry] = []
    /// How many times the drafts list was asked for (`refreshDrafts`).
    @ObservationIgnored var draftsRefreshes: Int = 0
    /// Which of those requests gave the list shown.
    @ObservationIgnored var draftsShown: Int = 0
    /// The attachment file Quick Look shows; `nil` when the panel is closed
    /// (`showInQuickLook(_:)`, `closeQuickLook()`).
    public internal(set) var quickLookURL: URL?
    /// The window it is shown over (see `AppModel+QuickLook`).
    var quickLookHost: QuickLookHost?
    /// A pending focus move for the view; cleared by `focusRequestHandled()`.
    public internal(set) var focusRequest: FocusRequest?
    /// Whether the main window's keys reach the list (`ListKeyboardObserver`):
    /// the current row then has its 2 pt focus ring. `false` until the window says so.
    public private(set) var listHasKeyboard: Bool = false
    /// Bumped each time the search field should take the keyboard; the field
    /// focuses itself through AppKit when it changes.
    public private(set) var searchFocusToken: Int = 0

    /// The mail core.
    @ObservationIgnored let service: MailService
    /// Reads the details shown when the pointer rests on a person's name.
    @ObservationIgnored private(set) lazy var contacts: ContactLookup = ContactLookup(service: service) { [weak self] in
        self?.ownAddresses ?? []
    }
    /// Password lookup and storage.
    @ObservationIgnored let secrets: SecretStore
    /// Deletes the secrets of removed accounts.
    @ObservationIgnored let leftSecrets: LeftSecrets
    /// Where the accounts' OpenPGP secret keys are kept between runs.
    @ObservationIgnored let pgpKeys: PgpKeyStore
    /// The user's own keys and certificates and the choice to search encrypted mail.
    public let encryption: EncryptionModel = EncryptionModel()
    /// Backup, import and the messages they put into the Outbox (see `AppModel+Backup`).
    public let backup: BackupModel = BackupModel()
    /// Relays the core's background events; kept alive while installed.
    @ObservationIgnored var eventRelay: CoreEventRelay?
    /// Debounce before a typed query runs.
    @ObservationIgnored private let searchDebounce: Duration
    /// The pending debounced search; exposed so tests can await it.
    @ObservationIgnored public private(set) var searchTask: Task<Void, Never>?
    /// `UserChoices.all` when the query that waits for the debounce was
    /// typed; `nil` when none waits.
    @ObservationIgnored private var typedQuery: Int?
    /// The sidebar row to return to when the search is cleared.
    @ObservationIgnored var selectionBeforeSearch: SidebarSelection?
    /// Wait after a send before the sync that sends it.
    @ObservationIgnored let sendSyncDelay: Duration

    /// How long after a send its follow-up (dropping the sent draft's model,
    /// reading the Outbox again) waits: `sendSyncDelay` is the wait for the
    /// default undo-send delay, and a longer or shorter delay shifts it.
    ///
    /// - Parameter undoSeconds: The delay the message was queued with.
    /// - Returns: The wait, never negative.
    func sendFollowUpDelay(undoSeconds: Int) -> Duration {
        max(.zero, sendSyncDelay + .seconds(undoSeconds - GeneralSettings.defaultUndoSendSeconds))
    }
    /// Debounce of compose previews (tests set it to zero).
    @ObservationIgnored let previewDebounce: Duration
    /// Debounce of recipient suggestions.
    @ObservationIgnored let suggestionDebounce: Duration
    /// Delay between the last compose edit and the autosave.
    @ObservationIgnored let autosaveDelay: Duration
    /// Least time between list refreshes driven by sync progress.
    @ObservationIgnored let progressRefreshInterval: Duration
    /// When sync progress last refreshed the list.
    @ObservationIgnored var lastProgressRefresh: ContinuousClock.Instant?
    /// The trailing refresh scheduled by sync progress; exposed so tests can await it.
    @ObservationIgnored public internal(set) var pendingProgressRefresh: Task<Void, Never>?
    /// Where attachments are written for Quick Look and Open.
    @ObservationIgnored let attachmentSession: AttachmentSession
    /// Removes the files written for Quick Look once it is done with them (replaced in tests).
    @ObservationIgnored var previewFiles: PreviewFiles
    /// Opens a file with its default app (injected for tests).
    @ObservationIgnored let openFile: @MainActor (URL) -> Void
    /// Opens a web page in the browser (injected for tests).
    @ObservationIgnored let openURL: @MainActor (URL) -> Void
    /// The pending post-send sync; exposed so tests can await it.
    @ObservationIgnored public internal(set) var sendFollowUpTask: Task<Void, Never>?
    /// The refresh that shows a just-queued message in its conversation and
    /// the list (`showQueuedMessage`); exposed so tests can await it.
    @ObservationIgnored public internal(set) var queuedRefreshTask: Task<Void, Never>?
    /// Each account's configured servers for Activity's error wording,
    /// looked up once (a `nil` value: none configured); see `activityServers(for:)`.
    @ObservationIgnored var activityServerCache: [Int64: ServerInfo?] = [:]
    /// The editor made last for each account (`accountEditor(for:)`), which goes on while it holds text that is not stored.
    @ObservationIgnored var accountEditors: [Int64: AccountEditor] = [:]
    /// Changes of the accounts' signature choices, one after the other (`changeSignatureChoices`).
    @ObservationIgnored let signatureChoiceSaves: SaveQueue = SaveQueue()
    /// Account removals under way, by account (`removeAccount`): a second
    /// request waits for the first, and quitting waits for them.
    @ObservationIgnored var accountRemovals: [Int64: Task<Void, Error>] = [:]
    /// Drafts and waiting messages being read, taken back or queued, which a removal waits for.
    @ObservationIgnored var workUnderWay: WorkUnderWay = WorkUnderWay()
    /// The messages Cancel took out of the Outbox that no list shows yet, by
    /// saved draft: until then only this holds them, should their account be
    /// removed (`holdTakenBack`).
    @ObservationIgnored var takenBack: [Int64: TakenBack] = [:]
    /// The message of the last notice that Undo came too late (`forgetTooLate`).
    @ObservationIgnored var tooLateToUndo: Int64?

    /// Create the model.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - secrets: Password lookup for sync.
    ///   - pageSize: Rows per list window.
    ///   - searchDebounce: Delay between typing and searching.
    ///   - undo: The undo model (tests inject a fast clock).
    ///   - sendSyncDelay: Wait after a send before syncing it out.
    ///   - previewDebounce: Debounce of compose previews.
    ///   - suggestionDebounce: Debounce of recipient suggestions.
    ///   - autosaveDelay: Delay between the last compose edit and the autosave.
    ///   - attachmentSession: Where attachments are written for Quick Look and Open.
    ///   - openFile: Opens a file with its default app.
    ///   - openURL: Opens a web page in the browser (a list's unsubscribe page).
    ///   - progressRefreshInterval: Least time between refreshes driven by sync progress.
    ///   - environment: Preferences, dock and notifications (inert unless the app passes `.live()`).
    ///   - activityStorage: Where the Activity log is kept (memory unless the app passes a file).
    ///   - storageStatsMemory: Where the Activity footer's statistics are remembered (memory unless the app passes a file).
    ///   - pendingSearchOptOut: Notes that the search of encrypted mail was turned off until the core has that (memory unless the app passes a file).
    ///   - themesFolder: Where imported themes are copied (`<data>/themes`); `nil` uses a fresh temporary folder.
    ///   - deliverySleep: How delivery timers wait (tests drive it by hand).
    ///   - pgpKeys: Where OpenPGP secret keys are kept (nowhere unless the app passes its store).
    public init(
        service: MailService,
        secrets: SecretStore,
        pageSize: UInt32 = MessageListModel.defaultPageSize,
        searchDebounce: Duration = AppModel.defaultSearchDebounce,
        undo: UndoModel = UndoModel(),
        sendSyncDelay: Duration = AppModel.defaultSendSyncDelay,
        previewDebounce: Duration = ComposeModel.defaultPreviewDebounce,
        suggestionDebounce: Duration = RecipientSuggester.defaultDebounce,
        autosaveDelay: Duration = ComposeModel.defaultAutosaveDelay,
        attachmentSession: AttachmentSession = .shared,
        openFile: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
        openURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
        progressRefreshInterval: Duration = .seconds(1),
        environment: AppEnvironment = .inert(),
        activityStorage: ActivityLogStorage = MemoryActivityLogStorage(),
        storageStatsMemory: StorageStatsMemory = MemoryStorageStatsMemory(),
        pendingSearchOptOut: PendingSearchOptOut = MemoryPendingSearchOptOut(),
        themesFolder: URL? = nil,
        deliverySleep: @escaping @Sendable (Duration) async throws -> Void = RealSleep.wait,
        pgpKeys: PgpKeyStore = .none()
    ) {
        self.pgpKeys = pgpKeys
        self.pendingSearchOptOut = pendingSearchOptOut
        self.delivery = DeliveryCoordinator(
            service: service, secrets: secrets, isOn: environment.startsServices, sleep: deliverySleep)
        self.activity = ActivityLog(storage: activityStorage, statsMemory: storageStatsMemory)
        self.progressRefreshInterval = progressRefreshInterval
        self.environment = environment
        self.notificationSettings = NotificationSettings(store: environment.preferences)
        let appearance: AppearanceSettings = AppearanceSettings(store: environment.preferences)
        self.appearance = appearance
        // Without a folder (tests), imports go to a fresh temporary folder, never the data directory.
        self.themes = ThemeLibrary(
            folder: themesFolder
                ?? FileManager.default.temporaryDirectory.appendingPathComponent(
                    "rimu-themes-\(UUID().uuidString)", isDirectory: true),
            store: environment.preferences)
        self.logos = SenderLogoStore(
            service: service, asksNetwork: environment.startsServices, isEnabled: { appearance.usesCompanyLogos })
        self.settings = SettingsModel()
        self.privacy = PrivacySettings(store: environment.preferences)
        let general: GeneralSettings = GeneralSettings(store: environment.preferences)
        self.general = general
        let reading: ReadingSettings = ReadingSettings(store: environment.preferences)
        self.reading = reading
        let simplified: SimplifiedChoices = SimplifiedChoices(simplifiesByDefault: { reading.simplifiesEmails })
        self.simplified = simplified
        self.keymap = KeymapSettings(store: environment.preferences)
        self.columns = MainColumns(store: environment.preferences)
        self.spotlight = SpotlightCoordinator(service: service, index: environment.systemSearch, settings: general)
        self.remoteSenders = RemoteSendersModel(service: service)
        self.blockedSenders = BlockedSendersModel(service: service)
        self.unsubscribe = UnsubscribeModel(service: service)
        self.invites = InviteModel(service: service)
        self.rules = RulesModel(service: service)
        self.savedSearches = SavedSearchesModel(service: service)
        self.templates = TemplatesModel(service: service)
        self.badge = BadgeController(dock: environment.dock)
        self.suggestionDebounce = suggestionDebounce
        self.autosaveDelay = autosaveDelay
        self.attachmentSession = attachmentSession
        previewFiles = PreviewFiles(session: attachmentSession)
        self.openFile = openFile
        self.openURL = openURL
        self.service = service
        self.searchDebounce = searchDebounce
        self.sendSyncDelay = sendSyncDelay
        self.previewDebounce = previewDebounce
        self.compose = ComposeCenter()
        self.outbox = OutboxModel(service: service)
        AccountIconStore.shared.use(preferences: environment.preferences)
        self.sidebar = SidebarModel(
            service: service, expansion: AccountExpansionStore(preferences: environment.preferences),
            folders: SidebarFolderStore(preferences: environment.preferences))
        self.list = MessageListModel(service: service, pageSize: pageSize)
        let translation: TranslationModel = TranslationModel(service: service, preferences: environment.preferences)
        self.translation = translation
        self.reader = ReaderModel(
            service: service, shownQuotes: { general.shownQuotes }, translationTarget: { translation.target },
            alwaysTranslated: { translation.settings.alwaysLanguages },
            simplifies: { simplified.isSimplified($0) })
        self.tabs = TabsModel()
        self.messageWindows = MessageWindowCenter()
        self.undo = undo
        self.sync = SyncCoordinator(service: service, secrets: secrets, isOn: environment.startsServices)
        self.push = PushCoordinator(service: service, secrets: secrets, isOn: environment.startsServices)
        self.palette = PaletteModel()
        self.secrets = secrets
        self.leftSecrets = LeftSecrets(preferences: environment.preferences, secrets: secrets)
        self.notifier = NewMailNotifier(
            service: service, settings: notificationSettings, poster: environment.notifications, now: environment.now)
        compose.editors.isThere = { [weak self] in self?.isThere($0) ?? false }
        tabs.onChoice = { [weak self] in
            // Not when a command brought the tab in front itself.
            if CommandTurn.Scope.current == nil {
                self?.placeChosen()
            }
        }
        sidebar.onLoaded = { [weak self] smart in self?.refreshBadge(smart: smart) }
        sidebar.onMailboxesVanished = { [weak self] vanished in await self?.mailboxesVanished(vanished) }
        sync.onAccountSynced = { [weak self] report in await self?.accountSynced(report) }
        delivery.account = { [weak self] id in self?.sidebar.accounts.first { $0.id == id } }
        delivery.onDelivered = { [weak self] id, outcome, duration in
            await self?.delivered(id, outcome: outcome, duration: duration)
        }
        // One toast at a time: a new undo offer replaces an error toast.
        undo.onPresent = { [weak self] in self?.clearErrorToast() }
        environment.notifications.setResponseHandler { [weak self] action, target in
            guard let self else {
                return
            }
            Task { await self.handleNotification(action, target: target) }
        }
    }

    // MARK: Lifecycle

    /// Load the sidebar and the default selection (All inboxes), unless a
    /// mailbox or a search was chosen meanwhile. A Spotlight result that
    /// started the app stays in front, or comes there once it is found: the
    /// default selection is shown behind it and counts as nobody's choice.
    /// Drafts whose account was removed before the app ended open in their windows.
    public func loadInitialState() async {
        let before: SidebarSelection? = sidebar.selection
        await sidebar.load()
        await savedSearches.load()
        await templates.load()
        // Awaited, so that it cannot delete a file the user attaches to a template right after.
        await collectTemplateFilesNow()
        await blockedSenders.load()
        await unsubscribe.load()
        if sidebar.selection == before, !list.isSearch, let selection = sidebar.defaultSelection {
            await select(selection, revealsMailboxTab: false)
        }
        await outbox.refresh()
        await refreshDrafts()
        await openLeftDrafts()
    }

    /// Load the initial state, sync once, and sync again every five minutes;
    /// check the tracker list in the background now and daily, and index
    /// mail for search by meaning and read scans in the background.
    public func start() async {
        await activity.load()
        await restoreStorageStats()
        // Measured now, so the Activity footer is current by the time it is opened.
        Task { [weak self] in await self?.refreshStorageStats() }
        await installObserver()
        // Before any mail is shown: the keys that open encrypted mail.
        await prepareEncryption()
        await loadInitialState()
        // In the background: the Keychain may ask or wait.
        Task { [leftSecrets, service] in await leftSecrets.retry(service: service) }
        startTrackerListSchedule()
        startMeaningIndexing()
        startReadingScans()
        await prepareLiveMail()
        spotlight.schedule()
        // Queued mail and actions go out at once, even while a long first download runs.
        deliverAll()
        // Conversations whose snooze ended while Rimu was closed return now.
        await armDueTimer()
        sync.startSchedule(every: Self.syncInterval) { [weak self] in
            self?.deliverForSyncingAccounts()
            await self?.outbox.refresh()
            await self?.reloadOutgoingRows()
            await self?.syncNow()
        }
        await syncNow()
    }

    /// Start a round for every idle account and wait for the rounds started
    /// here; each account's refreshes, notification mark, outbox and live
    /// updates follow as soon as its own round ends (`accountSynced`), so a
    /// long download never holds back another account.
    ///
    /// - Parameter accounts: The accounts to consider; all of them by default.
    public func syncNow(_ accounts: [AccountInfo]? = nil) async {
        guard await sync.syncAll(accounts: accounts ?? sidebar.accounts) else {
            return
        }
        if !sync.isSyncing {
            pendingProgressRefresh?.cancel()
            pendingProgressRefresh = nil
        }
    }

    /// "Receive Mail" (`⌘R`, the toolbar button, "Retry" in the status
    /// line): every live connection checks now (one waiting to reconnect
    /// tries at once instead of after up to five minutes, a live one syncs
    /// its inbox again), waiting mail of accounts mid-round goes out, and a
    /// round starts for every idle account.
    public func receiveMail() async {
        // A time that passed while the Mac slept is due now.
        deliverAll()
        await armDueTimer()
        await push.checkNow()
        deliverForSyncingAccounts()
        await syncNow()
    }

    /// Check one account for mail now ("Try Again" in its folder menus): its
    /// waiting mail goes out, its live connection checks at once, and a round
    /// starts unless one is running.
    ///
    /// - Parameter accountID: The account; nothing happens for one that can't sync.
    func receiveMail(for accountID: Int64) async {
        guard let account = sidebar.accounts.first(where: { $0.id == accountID }), account.canSync else {
            return
        }
        delivery.deliver(accountID)
        await push.checkNow([accountID])
        await syncNow([account])
    }

    // MARK: Navigation

    /// Show a sidebar row in the mailbox tab: clears the search, loads the
    /// first window and closes the reader. A query just typed is still
    /// searched for when nobody chose the row.
    ///
    /// - Parameters:
    ///   - selection: The row (smart mailbox, account inbox or folder).
    ///   - revealsMailboxTab: Whether the mailbox tab is brought to the
    ///     front; `false` changes it behind a conversation tab that is shown
    ///     (the folder it showed went away, or the app starts), which counts as nobody's
    ///     choice.
    public func select(_ selection: SidebarSelection, revealsMailboxTab: Bool = true) async {
        if revealsMailboxTab {
            noteChoice(.list)
        }
        await changing(.list) { await showMailbox(selection, revealsMailboxTab: revealsMailboxTab) }
    }

    /// Carry out `select`.
    ///
    /// - Parameters:
    ///   - selection: The row.
    ///   - revealsMailboxTab: Whether the mailbox tab is brought to the front.
    private func showMailbox(_ selection: SidebarSelection, revealsMailboxTab: Bool) async {
        if revealsMailboxTab {
            revealMailboxTab()
            cancelTypedQuery()
            columns.closeSidebarOverList()
        }
        if typedQuery == nil {
            searchText = ""
        }
        selectionBeforeSearch = nil
        if selection == .outbox {
            backup.heldMessages = 0
        }
        if revealsMailboxTab {
            backup.recoveryLoss = nil
        }
        sidebar.select(selection)
        reader.clear(isChoice: revealsMailboxTab)
        await endTabHighlights()
        guard sidebar.selection == selection else {
            // Another row was chosen or a search ran meanwhile.
            return
        }
        await listShown(sidebar.source(for: selection))
    }

    /// Show a source in the list. The commands that wait for it begin when
    /// its first window is there; they are dropped when that cannot be read,
    /// or the list shows something else by then.
    ///
    /// - Parameter source: What to show.
    func listShown(_ source: ListSource) async {
        await list.show(source)
        if list.source == source, list.loadError == nil {
            runningTurn?.arrive()
        }
    }

    /// Show one mailbox (a folder, or any mailbox by id).
    ///
    /// - Parameter id: The mailbox.
    public func selectMailbox(_ id: Int64) async {
        await select(.mailbox(id: id))
    }

    /// Open a message: select it, render it and mark it read (in a mailbox).
    ///
    /// - Parameter id: The message, or `nil` to close the reader.
    public func open(_ id: UInt64?) async {
        await show(id, markRead: true)
    }

    /// Called when a row scrolled into view; loads the next window near the end.
    ///
    /// - Parameter id: The visible row.
    public func rowAppeared(_ id: UInt64) async {
        await list.loadMoreIfNeeded(near: id)
        showListedRow()
    }

    /// The reader takes over the row the list has for the open message:
    /// reading on in a search reads the listed rows again, flags included,
    /// and the reader's buttons go by the row the commands act on.
    func showListedRow() {
        guard let shown = reader.state.row, let row = list.rows.first(where: { $0.id == shown.id }), row != shown else {
            return
        }
        reader.refresh(row)
    }

    // MARK: Search

    /// Update the search text and run the search after the debounce.
    ///
    /// Empty text returns to the mailbox shown before the search. The typing
    /// counts as the choice, not the search that runs later: what is opened
    /// in between stays in front of the results.
    ///
    /// - Parameters:
    ///   - text: The field's new text.
    ///   - caret: The caret after the change when the app made it (a chosen
    ///     hint); `nil` reads it from the field editor.
    public func updateSearch(_ text: String, caret: Int? = nil) {
        guard text != searchText else {
            return
        }
        searchText = text
        // A change of text replaces any selection: the caret is plain again.
        searchSelectionLength = 0
        if let caret {
            searchCaret = caret
        }
        refreshSearchHints(textChanged: true, readsCaret: caret == nil)
        searchTask?.cancel()
        noteChoice(.list)
        let typed: Int = choices.all
        typedQuery = typed
        let debounce: Duration = searchDebounce
        searchTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: debounce)
            } catch {
                return
            }
            guard let self else {
                return
            }
            typedQuery = nil
            await applySearch(text, revealsMailboxTab: typed == choices.all)
        }
    }

    /// Drop a query that waits for the debounce: another one is searched
    /// for, or a mailbox was chosen.
    func cancelTypedQuery() {
        searchTask?.cancel()
        typedQuery = nil
    }

    /// Leave the search field for the results (Arrow Down in the field): open
    /// the first result and ask for list focus, keeping the query and the
    /// results. Does nothing unless search results are shown.
    ///
    /// - Returns: The task that loads the result.
    @discardableResult
    func startOnSearchResults() -> Task<Void, Never> {
        guard list.isSearch, let first = list.rows.first else {
            return Task {}
        }
        commandOrder.rowClicked(first.id, keepsSelection: false)
        let move: CursorMove = beginShow(first.id, markRead: true)
        focusRequest = .list
        return Task { await finish(move) }
    }

    /// Carry out `startOnSearchResults`.
    public func moveFromSearchToResults() async {
        await startOnSearchResults().value
    }

    /// Clear the search from a click or Esc in the field: the field is empty
    /// at once, and commands given from now on wait for the mailbox.
    ///
    /// - Returns: The task.
    @discardableResult
    func startClearingSearch() -> Task<Void, Never> {
        cancelTypedQuery()
        searchText = ""
        noteChoice(.list)
        return startChanging(.list) { await self.clearSearch() }
    }

    /// Clear the search immediately and return to the mailbox.
    public func clearSearch() async {
        noteChoice(.list)
        cancelTypedQuery()
        searchText = ""
        await applySearch("")
        focusRequest = .list
    }

    /// Show results for a query, or the mailbox again for an empty one.
    ///
    /// - Parameters:
    ///   - text: The query.
    ///   - revealsMailboxTab: Whether the mailbox tab is brought to the
    ///     front; `false` changes it behind what was opened after the query
    ///     was typed.
    func applySearch(_ text: String, revealsMailboxTab: Bool = true) async {
        await changing(.list) { await showResults(of: text, revealsMailboxTab: revealsMailboxTab) }
    }

    /// Carry out `applySearch`.
    ///
    /// - Parameters:
    ///   - text: The query.
    ///   - revealsMailboxTab: Whether the mailbox tab is brought to the front.
    private func showResults(of text: String, revealsMailboxTab: Bool) async {
        let query: String = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            // The chosen order lasts until the field is cleared.
            searchSort = .relevance
            sortMenu = nil
            guard list.isSearch else {
                return
            }
            let selection: SidebarSelection? = selectionBeforeSearch ?? sidebar.defaultSelection
            selectionBeforeSearch = nil
            if let selection {
                await select(selection, revealsMailboxTab: revealsMailboxTab)
            } else {
                reader.clear(isChoice: revealsMailboxTab)
                await endTabHighlights()
                await listShown(.none)
            }
            return
        }
        if revealsMailboxTab {
            revealMailboxTab()
        }
        if !list.isSearch {
            selectionBeforeSearch = sidebar.selection
        }
        sidebar.select(nil)
        reader.clear(isChoice: revealsMailboxTab)
        if case .search(let shown, _) = list.source, shown != query {
            await endTabHighlights()
            guard searchText == text, sidebar.selection == nil else {
                // Another query was typed or a mailbox chosen meanwhile.
                return
            }
        }
        await listShown(.search(query: query, sort: searchSort))
    }

    // MARK: Commands

    /// Carry out a command. A command that acts through the row's mailbox
    /// shows `noMailboxForActions` instead when the row has none or its
    /// folder is no longer listed (it went).
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - origin: What Reply, Reply all and Forward answer; `nil` for
    ///     what is shown when the command begins to run (see `start`).
    public func perform(_ command: MailCommand, from origin: ReplyOrigin? = nil) async {
        await perform(command, from: origin, on: commandTarget())
    }

    /// Carry out a command on what it was given for (`perform(_:from:)`).
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - origin: What Reply, Reply all and Forward answer; `nil` for
    ///     what is shown when the command begins to run.
    ///   - target: What every other command about a conversation acts on.
    func perform(_ command: MailCommand, from origin: ReplyOrigin? = nil, on target: CommandTarget) async {
        let order: CommandOrder = order(for: target)
        if command == .undo, CommandTurn.Scope.current == nil, messageFileUnavailableReason(.undo) == nil {
            await startUndo(in: order).value
            return
        }
        guard CommandTurn.Scope.current == nil, let change = change(by: command, on: target),
            let turn = takeTurn(change, in: order)
        else {
            await carryOut(command, from: origin, on: target)
            return
        }
        await run(command, from: origin, on: target, as: turn, in: order)
    }

    /// Carry out a command, within its turn when it has one (`run`).
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - origin: What Reply, Reply all and Forward answer; `nil` for
    ///     what is shown now.
    ///   - target: What every other command about a conversation acts on.
    func carryOut(_ command: MailCommand, from origin: ReplyOrigin?, on target: CommandTarget) async {
        // Taken before anything below waits.
        let origin: ReplyOrigin = origin ?? replyOrigin()
        if target.sourceWindow != nil, Self.actsOnSourceWindow(command) {
            // A source window has the keyboard: the three commands are about its message.
            await performInSourceWindow(command, of: target)
            return
        }
        if let reason = messageFileUnavailableReason(command) {
            notice = reason
            return
        }
        if command == .clearSearch, let find = findToLeave {
            leaveFind(find)
            return
        }
        if target.place.window.isMessageWindow, !Self.runsInMessageWindow(command) {
            // A message window has the keyboard: the main window's list, search and overlays stay put.
            return
        }
        if target.isInOutbox, await performInOutbox(command, on: target.outgoingID) {
            return
        }
        if command == .clearSearch, !list.multi.isEmpty, mayComeInFront {
            // Esc clears the selection first, but not one made after the key.
            await leaveSelection()
            return
        }
        if let selection = target.selection, await performBulk(command, on: selection, in: target.place) {
            return
        }
        if Self.actsThroughMailbox(command), let row = target.row, row.mailboxId == nil || !actionMailboxIsListed(row) {
            notice = Self.noMailboxForActions
            return
        }
        switch command {
        case .next, .previous, .nextInThread, .previousInThread, .lastInThread, .firstInThread, .toggleSelection,
            .extendSelectionDown, .extendSelectionUp, .openConversation, .findInMessage:
            guard CommandTurn.Scope.current?.goesOn ?? true else {
                // The user went somewhere else before this began: it is not about that.
                return
            }
            if stepNeedsMoreRows(command) {
                guard await readRowsForStep() else {
                    return
                }
            }
            let place: WindowPlace? = CommandTurn.Scope.current?.isLeft == true ? WindowPlace(tab: target.place.tab) : nil
            let moved: CursorMove? = WindowPlace.$left.withValue(place) {
                moveCursor(command, in: target.place.tab?.reader ?? reader)
            }
            if let move = moved {
                runningTurn?.arrive()
                await finish(move)
            }
        case .archive:
            await move(
                .archive, of: target, label: "Archived", failure: MailCommand.archive.title,
                message: { service, mailbox, message in try service.archive(mailboxId: mailbox, messageId: message) },
                thread: { service, mailbox, thread in try service.archiveThread(mailboxId: mailbox, threadId: thread) }
            )
        case .trash:
            if await askToDelete(target) {
                // Already in Trash: the confirmation decides.
                return
            }
            await move(
                .trash, of: target, label: "Moved to Trash", failure: MailCommand.trash.title,
                message: { service, mailbox, message in try service.trash(mailboxId: mailbox, messageId: message) },
                thread: { service, mailbox, thread in try service.trashThread(mailboxId: mailbox, threadId: thread) }
            )
        case .spam:
            await performSpam(on: target)
        case .snooze:
            await performSnooze(on: target)
        case .toggleStar:
            guard let row = target.row else { return }
            let starred: Bool = !row.isStarred
            await setFlag(of: target, label: starred ? "Starred" : "Unstarred", failure: starred ? "Star" : "Unstar", change: { $0.isStarred = starred }) {
                service, mailbox, message in
                try service.setStarred(mailboxId: mailbox, messageId: message, starred: starred)
            }
        case .markUnread:
            await setRead(false, of: target)
        case .markRead:
            await setRead(true, of: target)
        case .toggleRead:
            guard let row = target.row else { return }
            await setRead(!row.isRead, of: target)
        case .focusSearch:
            focusRequest = .search
            searchFocusToken += 1
        case .clearSearch:
            // Esc closes the sidebar open over the list first.
            if !columns.closeSidebarOverList() {
                await clearSearch()
            }
        case .undo:
            // Not from a key or a menu: `start` and `perform` have that done at once.
            await carryOut(undoRequest(in: order(for: target)))
        case .sync:
            await receiveMail()
        case .compose:
            composeNew()
        case .reply:
            await reply(all: false, from: origin)
        case .replyAll:
            await reply(all: true, from: origin)
        case .forward:
            await forward(from: origin)
        case .openCommandPalette:
            openPalette()
        case .addAccount:
            beginOnboarding()
        case .openInNewTab:
            guard target.place.tab == nil, let id = target.row?.id else { return }
            await openInNewTab(id)
        case .openInNewWindow:
            guard target.place.tab == nil, let id = target.row?.id else { return }
            await openInWindow(id)
        case .closeTab:
            if let tab = target.place.tab {
                tabs.close(tab)
            }
        case .goToInbox:
            await goToInbox()
        case .showActivity:
            activityWindowRequest += 1
        case .selectAll:
            // Not when it was given in a mail tab, which has no list, and the mailbox tab came in front since.
            guard target.place.tab == nil else { return }
            await selectAllConversations()
        case .move:
            if let row = target.row {
                openMovePicker(for: [row], in: target.place)
            }
        case .label:
            if let row = target.row {
                await openLabelPicker(for: [row], in: target.place)
            }
        case .print:
            await printOpen(.message, of: target.open)
        case .printConversation:
            await printOpen(.conversation, of: target.open)
        case .copyMessageMarkdown:
            // A source window shows no mail to copy as Markdown.
            await copyMarkdown(.message, of: target.sourceWindow == nil ? target.open : nil)
        case .copyConversationMarkdown:
            // A source window shows no mail to copy as Markdown.
            await copyMarkdown(.conversation, of: target.sourceWindow == nil ? target.open : nil)
        case .saveSearch:
            beginSavingSearch()
        case .filterUnread:
            await toggleQuickFilter(.unread)
        case .filterStarred:
            await toggleQuickFilter(.starred)
        case .filterAttachments:
            await toggleQuickFilter(.attachments)
        case .saveMessage:
            await saveMessageOpen(of: target)
        case .saveAllAttachments:
            await saveAllAttachmentsOpen(of: target.open)
        case .showHeaders:
            await showSourceOpen(.headers, of: target)
        case .showRawMessage:
            await showSourceOpen(.raw, of: target)
        case .findNextMatch:
            await target.openFind?.step(by: 1)
        case .findPreviousMatch:
            await target.openFind?.step(by: -1)
        }
    }

    /// Whether a command changes the open message through its mailbox.
    ///
    /// - Parameter command: The command.
    /// - Returns: `true` for archive, trash and flag changes.
    static func actsThroughMailbox(_ command: MailCommand) -> Bool {
        switch command {
        case .archive, .trash, .spam, .toggleStar, .markUnread, .markRead, .toggleRead:
            return true
        case .next, .previous, .focusSearch, .clearSearch, .undo, .sync, .compose, .reply, .replyAll, .forward,
            .nextInThread, .previousInThread, .lastInThread, .firstInThread, .openCommandPalette, .addAccount,
            .openInNewTab, .openInNewWindow, .closeTab, .openConversation, .goToInbox, .showActivity, .toggleSelection,
            .extendSelectionDown, .extendSelectionUp, .selectAll, .move, .label, .print, .printConversation,
            .copyMessageMarkdown, .copyConversationMarkdown,
            .saveSearch,
            .filterUnread, .filterStarred, .filterAttachments, .snooze, .saveMessage, .showHeaders, .showRawMessage, .saveAllAttachments,
            .findInMessage, .findNextMatch, .findPreviousMatch:
            return false
        }
    }

    /// Whether a command can run now (for menus and buttons).
    ///
    /// - Parameter command: The command.
    /// - Returns: `true` when it would do something.
    public func canPerform(_ command: MailCommand) -> Bool {
        unavailableReason(command) == nil
    }

    /// Why a command cannot run now, shown in the palette and tooltips.
    ///
    /// - Parameter command: The command.
    /// - Returns: The reason, or `nil` when it can run.
    public func unavailableReason(_ command: MailCommand) -> String? {
        if sources.focused != nil, Self.actsOnSourceWindow(command) {
            return nil
        }
        if let reason = messageFileUnavailableReason(command) {
            return reason
        }
        if command == .clearSearch, findToLeave != nil {
            return nil
        }
        if messageWindows.focused != nil, !Self.runsInMessageWindow(command) {
            return Self.notInMessageWindow
        }
        switch command {
        case .archive, .trash, .toggleStar, .markUnread, .markRead, .toggleRead:
            guard let row = actionRow else {
                return "Open a message first"
            }
            return row.mailboxId == nil ? Self.noMailboxForActions : nil
        case .spam:
            return spamUnavailableReason
        case .snooze:
            return snoozeUnavailableReason
        case .next, .previous:
            if tabs.active != nil {
                return Self.notInMailTab
            }
            return list.rows.isEmpty ? "The list is empty" : nil
        case .focusSearch:
            return nil
        case .clearSearch:
            return !searchText.isEmpty || list.isSearch || columns.showsSidebarOverList ? nil : "No search to clear"
        case .undo:
            return undo.newest == nil ? "Nothing to undo" : nil
        case .sync:
            // Also while a round runs: the live connections are still asked to check now.
            return sidebar.accounts.contains(where: \.canSync) ? nil : "No account to receive mail for"
        case .compose:
            return sidebar.accounts.isEmpty ? "Add an account first" : nil
        case .reply, .replyAll:
            return actionRow == nil ? "Open a message first" : nil
        case .forward:
            return actionRow == nil ? "Open a message first" : nil
        case .nextInThread, .previousInThread, .lastInThread, .firstInThread:
            return activeReader.state.messages.count > 1 ? nil : "Open a conversation with several messages"
        case .openCommandPalette:
            return palette.isOpen ? "The palette is open" : nil
        case .addAccount:
            return onboarding != nil ? "Already adding an account" : nil
        case .openInNewTab, .openInNewWindow:
            if tabs.active != nil {
                return Self.notInMailTab
            }
            return list.selectedRow == nil ? "Open a message first" : nil
        case .closeTab:
            return tabs.active == nil ? "No mail tab open" : nil
        case .openConversation:
            if tabs.active != nil {
                return Self.notInMailTab
            }
            return list.rows.isEmpty ? "The list is empty" : nil
        case .goToInbox:
            return sidebar.accounts.isEmpty ? "Add an account first" : nil
        case .showActivity:
            return nil
        case .toggleSelection, .extendSelectionDown, .extendSelectionUp, .selectAll:
            return selectionAllowed ? nil : "Not in this list"
        case .move:
            return actionRow == nil ? "Open a message first" : nil
        case .label:
            guard let row = actionRow else {
                return "Open a message first"
            }
            return usesLabels(row) ? nil : "Gmail only"
        case .print, .printConversation, .copyMessageMarkdown, .copyConversationMarkdown:
            return printUnavailableReason
        case .saveAllAttachments:
            return saveAllUnavailableReason
        case .saveMessage, .showHeaders, .showRawMessage:
            return sourceUnavailableReason
        case .saveSearch:
            if tabs.active != nil {
                return Self.notInMailTab
            }
            return saveSearchUnavailableReason
        case .filterUnread, .filterStarred, .filterAttachments:
            return quickFilterUnavailableReason
        case .findInMessage:
            return findUnavailableReason
        case .findNextMatch, .findPreviousMatch:
            return openFind == nil ? Self.nothingToFind : nil
        }
    }

    /// Tell the model the view has applied `focusRequest`.
    public func focusRequestHandled() {
        focusRequest = nil
    }

    /// Tell the model whether the main window's keys reach the list now.
    ///
    /// - Parameter hasKeyboard: `true` while the window is key and no text field is edited.
    public func listKeyboardChanged(_ hasKeyboard: Bool) {
        guard hasKeyboard != listHasKeyboard else {
            return
        }
        listHasKeyboard = hasKeyboard
    }

    /// Hide the notice.
    public func dismissNotice() {
        notice = nil
    }

    // MARK: Private

    /// Select a list row and open it in the reader: its conversation, with
    /// the default message expanded in mailbox lists and the found message
    /// expanded for a search result.
    ///
    /// Mark-read rule: only messages the reader expands are marked read (the
    /// first unread one when opening, later any message expanded by a click or
    /// `n`/`p`); the row reads as read once every message of the thread is.
    ///
    /// - Parameters:
    ///   - id: The row, or `nil` to close the reader.
    ///   - markRead: Whether to mark the expanded messages read.
    ///   - child: A message of the row's conversation to select (a child row)
    ///     and expand instead of the default choice; `nil` selects the row itself.
    ///   - isChoice: Whether somebody chose the row (`ReaderModel.choices`);
    ///     `false` for the next one after a command took one away.
    func show(_ id: UInt64?, markRead: Bool, child: UInt64? = nil, isChoice: Bool = true) async {
        await finish(beginShow(id, markRead: markRead, child: child, isChoice: isChoice))
    }

    /// Expand a message of the conversation on screen (a click on a collapsed
    /// row, in the mailbox tab or a mail tab) and mark it read.
    ///
    /// - Parameter id: The message.
    public func expandMessage(_ id: UInt64) async {
        await startExpanding(id).value
    }

    /// Carry out `expandMessage` from a click: the focus is on the message at
    /// once, so that Reply right after it answers that one.
    ///
    /// - Parameter id: The message.
    /// - Returns: The task that shows its text.
    @discardableResult
    func startExpanding(_ id: UInt64) -> Task<Void, Never> {
        startTurning(to: id) { $0.beginExpand(id) }
    }

    /// Expand or collapse a message of the conversation on screen (a click on its header).
    ///
    /// - Parameter id: The message.
    public func toggleMessage(_ id: UInt64) async {
        await startToggling(id).value
    }

    /// Carry out `toggleMessage` from a click, as `startExpanding` does.
    ///
    /// - Parameter id: The message.
    /// - Returns: The task that shows its text.
    @discardableResult
    func startToggling(_ id: UInt64) -> Task<Void, Never> {
        startTurning(to: id) { $0.beginToggle(id) }
    }

    /// Turn to a message of the conversation on screen, or reopen it in
    /// compose when it is a draft that is not expanded.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - turn: Expands or collapses it in the reader; returns what is left to do.
    /// - Returns: The task that does the rest.
    private func startTurning(to id: UInt64, _ turn: @escaping @MainActor (ReaderModel) -> FocusMove?) -> Task<Void, Never> {
        let shown: ReaderModel = activeReader
        noteChoice(in: shown)
        if shown.state.messages.contains(where: { $0.id == id && !$0.isExpanded && isDraft($0.message) }) {
            return startOpeningEditor {
                Task {
                    guard await !reopenIfDraft(id) else {
                        return
                    }
                    editorStaysAway()
                    if let arrival = turn(shown) {
                        await finish(.message(arrival, in: shown))
                    }
                }
            }
        }
        guard let arrival = turn(shown) else {
            return Task {}
        }
        return Task { await finish(.message(arrival, in: shown)) }
    }

    /// Mark newly expanded unread messages read, without undo offers, and
    /// update the list row: directly for the mailbox tab's reader, by
    /// reloading the list for a mail tab's.
    ///
    /// - Parameters:
    ///   - messages: The messages the reader expanded.
    ///   - shown: The reader that expanded them; the mailbox tab's when `nil`.
    func markExpandedRead(_ messages: [MessageRow], in shown: ReaderModel? = nil) async {
        let target: ReaderModel = shown ?? reader
        let unread: [MessageRow] = messages.filter { message in
            !message.isRead && message.mailboxId != nil && !(marked[message.threadId].map { $0 > target.expandedAt } ?? false)
        }
        guard !unread.isEmpty else {
            return
        }
        let isMailboxReader: Bool = target === reader
        let service: MailService = self.service
        let targets: [(Int64, UInt64)] = unread.compactMap { row in row.mailboxId.map { ($0, row.id) } }
        let ids: [UInt64] = unread.map(\.id)
        target.setRead(ids, read: true)
        list.setChildrenRead(ids, read: true, isStored: false)
        if isMailboxReader {
            updateRowReadState()
        }
        let earlier: Task<Void, Error>? = markingExpanded
        let marking: Task<Void, Error> = Task {
            _ = await earlier?.result
            try await Background.run {
                for (mailbox, message) in targets {
                    _ = try service.setRead(mailboxId: mailbox, messageId: message, read: true)
                }
            }
        }
        markingExpanded = marking
        do {
            try await marking.value
            list.readIsStored(ids)
            await sidebar.load()
            if !isMailboxReader {
                await list.reload()
            }
        } catch {
            target.setRead(ids, read: false)
            list.setChildrenRead(ids, read: false)
            if isMailboxReader {
                updateRowReadState()
            }
            notice = "Could not mark as read: \(ErrorText.describe(error))"
        }
    }

    /// The user marks conversations read or unread: a message of theirs
    /// expanded before that is not marked read any more.
    ///
    /// - Parameter rows: Their rows.
    func noteMarks(_ rows: [MessageRow]) {
        for row in rows {
            marked[row.threadId] = .now
        }
    }

    /// The selected row reads as read when every message the reader holds is
    /// read, and a search result, which is one message, when that one is.
    private func updateRowReadState() {
        guard let id = list.selectedID, reader.state.row?.id == id else {
            return
        }
        let shown: MessageRow? = list.isSearch ? reader.state.messages.first { $0.id == id }?.message : nil
        let isRead: Bool = shown?.isRead ?? reader.allRead
        list.update(id) { $0.isRead = isRead }
    }

    /// Run a move action (archive, trash) on the command's row, through the
    /// row's own mailbox: the whole conversation in mailbox lists (one undo
    /// for all its messages), the single message in search results. The row
    /// leaves the list, from search results only when it is not found any more
    /// (`goOnInSearch`), and the next row opens, unless another row was opened
    /// before the action ended.
    ///
    /// The move is logged in Activity with the time the call took.
    ///
    /// - Parameters:
    ///   - kind: Archive or trash, for the Activity log.
    ///   - target: What the command acts on.
    ///   - label: The undo bar label.
    ///   - failure: The action named as a command, for "<failure> failed: …".
    ///   - message: The per-message bridge call (service, mailbox, message) to an action id.
    ///   - thread: The per-thread bridge call (service, mailbox, thread) to action ids.
    func move(
        _ kind: ActivityMove,
        of target: CommandTarget,
        label: String,
        failure: String,
        message: @escaping @Sendable (MailService, Int64, UInt64) throws -> Int64,
        thread: @escaping @Sendable (MailService, Int64, Int64) throws -> [Int64]
    ) async {
        guard let row = target.row, let mailbox = row.mailboxId else {
            return
        }
        let service: MailService = self.service
        let id: UInt64 = row.id
        let threadID: Int64 = row.threadId
        let wholeThread: Bool = target.wholeThread
        let place: CommandPlace = target.place
        let accountID: Int64? = sidebar.account(owning: mailbox)?.id
        let started: ContinuousClock.Instant = ContinuousClock.now
        do {
            let actions: UndoOffer.Actions = try await Background.run {
                wholeThread
                    ? .group(try thread(service, mailbox, threadID))
                    : .single(try message(service, mailbox, id))
            }
            logMove(kind, conversation: wholeThread, mailboxID: mailbox, duration: ContinuousClock.now - started)
            guard isInList(place) else {
                // A mail tab's or message window's conversation is gone from its
                // mailbox: close it and refresh the mailbox tab, whose list may
                // show it. So may the list of another mailbox chosen meanwhile.
                offerUndo(UndoOffer(kind: .move(actions, messageID: id), label: label, accountID: accountID))
                await leaveTab(of: place)
                return
            }
            let wasSelected: Bool = list.selectedID == id
            guard !list.isSearch else {
                offerUndo(UndoOffer(kind: .move(actions, messageID: id), label: label, accountID: accountID))
                await goOnInSearch(
                    after: [row], of: wholeThread ? .conversation : .message, by: actions.ids, movesCursor: wasSelected)
                await sidebar.load()
                return
            }
            let next: UInt64? = list.remove(id)
            offerUndo(UndoOffer(kind: .move(actions, messageID: id), label: label, accountID: accountID))
            let opening: CursorMove = wasSelected ? beginShow(next, markRead: true, isChoice: false) : .nothing
            // The cursor is on the next row: a command that waits need not see it load.
            runningTurn?.arrive()
            await finish(opening)
            await sidebar.load()
        } catch {
            notice = "\(failure) failed: \(ErrorText.describe(error))"
        }
    }

    /// After a command moved the conversation of a mail tab or a message
    /// window: close that and refresh the mailbox tab. The next command can
    /// begin once the list does not show the conversation any more.
    ///
    /// - Parameter place: Where the command was given.
    func leaveTab(of place: CommandPlace) async {
        let tab: MailTab? = place.tabToClose
        if let tab {
            closeDetached(tab)
        }
        await refreshAfterChange()
        if tab != nil, list.loadError == nil {
            runningTurn?.arrive()
        }
    }

    /// Star or unstar the newest message of the command's row.
    ///
    /// - Parameters:
    ///   - target: What the command acts on.
    ///   - label: The undo bar label.
    ///   - failure: The action named as a command ("Star"), for "<failure> failed: …".
    ///   - change: The local change to the row.
    ///   - action: The bridge call; returns the action id or `nil` when nothing changed.
    private func setFlag(
        of target: CommandTarget,
        label: String,
        failure: String,
        change: @escaping (inout MessageRow) -> Void,
        action: @escaping @Sendable (MailService, Int64, UInt64) throws -> Int64?
    ) async {
        guard let row = target.row, let mailbox = row.mailboxId else {
            return
        }
        let service: MailService = self.service
        let id: UInt64 = row.id
        do {
            let actionID: Int64? = try await Background.run { try action(service, mailbox, id) }
            if let tab = target.place.tab {
                var updated: MessageRow = row
                change(&updated)
                tab.reader.refresh(updated)
            }
            list.update(id, change)
            if let updated = list.selectedRow {
                reader.refresh(updated)
            }
            if let actionID {
                offerUndo(
                    UndoOffer(
                        kind: .flag(.single(actionID), messageID: id), label: label,
                        accountID: sidebar.account(owning: mailbox)?.id))
            }
            runningTurn?.arrive()
            await sidebar.load()
        } catch {
            notice = "\(failure) failed: \(ErrorText.describe(error))"
        }
    }

    /// Mark the command's row read or unread: the whole conversation in mailbox
    /// lists (`setThreadRead`, one undo), the single message in search results.
    ///
    /// - Parameters:
    ///   - read: The wanted state.
    ///   - target: What the command acts on.
    private func setRead(_ read: Bool, of target: CommandTarget) async {
        guard let row = target.row, let mailbox = row.mailboxId else {
            return
        }
        let service: MailService = self.service
        let id: UInt64 = row.id
        let threadID: Int64 = row.threadId
        let wholeThread: Bool = target.wholeThread
        let tab: MailTab? = target.place.tab
        let accountID: Int64? = sidebar.account(owning: mailbox)?.id
        let label: String = read ? "Marked read" : "Marked unread"
        // It comes after the mark a message got by being expanded.
        _ = await markingExpanded?.result
        let failure: String = read ? MailCommand.markRead.title : MailCommand.markUnread.title
        do {
            let actions: UndoOffer.Actions? = try await Background.run {
                if wholeThread {
                    let ids: [Int64] = try service.setThreadRead(mailboxId: mailbox, threadId: threadID, read: read)
                    return ids.isEmpty ? nil : .group(ids)
                }
                return try service.setRead(mailboxId: mailbox, messageId: id, read: read).map { .single($0) }
            }
            if let tab {
                tab.reader.setRead(tab.reader.state.messages.map(\.id), read: read)
                if let actions {
                    offerUndo(UndoOffer(kind: .flag(actions, messageID: id), label: label, accountID: accountID))
                }
                await refreshAfterChange()
                runningTurn?.arrive()
                return
            }
            list.update(id) { $0.isRead = read }
            list.setChildrenRead(wholeThread ? list.children(of: id).map(\.id) : [id], read: read)
            showRead([row], read: read, scope: target.place.scope)
            if let actions {
                offerUndo(UndoOffer(kind: .flag(actions, messageID: id), label: label, accountID: accountID))
            }
            runningTurn?.arrive()
            await sidebar.load()
        } catch {
            notice = "\(failure) failed: \(ErrorText.describe(error))"
        }
    }

    /// Whether Undo of an action changes what the next command acts on: the
    /// rows of the list on screen, their marks or the cursor.
    ///
    /// - Parameter offer: The action.
    /// - Returns: `false` when the next command need not wait.
    func movesCursorBack(_ offer: UndoOffer) -> Bool {
        switch offer.kind {
        case .move, .flag, .markedAllRead, .deletedForGood, .send, .snooze, .unsnooze, .scheduledSend:
            return true
        case .folderCreated(_, let mailboxID, _, _):
            return sidebar.selection == .mailbox(id: mailboxID)
        case .remoteSender, .senderBlock, .senderAddress, .outgoingCancelled, .draftDiscarded, .themeRemoved, .ruleRemoved,
            .templateRemoved, .savedSearchRemoved, .unsubscribeEmail, .inviteAnswer, .folderRenamed, .folderMoved, .labelsSorted, .folderDeleted, .done,
            .savedFiles, .copied:
            return false
        }
    }

    /// Note that the main window closed: what was asked for in it is over.
    func mainWindowClosed() {
        mainWindowClosings += 1
        hasMainWindow = false
    }

    /// Note that the main window is open.
    func mainWindowOpened() {
        hasMainWindow = true
    }

    /// Take back one action: a move or flag through the core's action queue
    /// (then reload and reselect the message), a send by cancelling it, a
    /// removed sender rule by setting it again. A refusal shows the failure
    /// notice, and the action is gone from the history. A move, a flag, a batch
    /// or a removed rule that an error kept from being undone stays there for another try.
    /// The next command can begin when the list and the cursor are where this
    /// puts them, and not at all when what was to come back did not: it would
    /// act on something else, and hide why. Nor when a text came back in a
    /// window or in the reply box: the keys belong to that, and not to the mail behind it.
    ///
    /// - Parameter request: What to take back, asked of the core already
    ///   when that has a time limit.
    func takeBack(_ request: UndoRequest) async {
        guard request.offer.opensText else {
            await showTakenBack(request)
            return
        }
        await openingEditor { await showTakenBack(request) }
    }

    /// Carry out `takeBack`.
    ///
    /// - Parameter request: What to take back.
    private func showTakenBack(_ request: UndoRequest) async {
        let offer: UndoOffer = request.offer
        defer { request.work.map { workUnderWay.end($0) } }
        if waitsForServer(offer) {
            CommandTurn.Scope.current?.arrive()
        }
        let windowRequests: Int = compose.windowRequests
        let box: QuickReplyModel? = openQuickReplyBox
        let outcome: UndoOutcome = await outcome(of: request, answer: await request.answer?.value ?? .notAsked)
        undo.undoEnded(offer, failed: outcome == .failed)
        switch outcome {
        case .takenBack:
            if compose.windowRequests != windowRequests || openQuickReplyBox.map({ $0 !== box }) ?? false {
                // The keys after it are the text's (`EditorsAhead`).
                break
            } else if movesCursorBack(offer) {
                undoArrived()
            } else {
                CommandTurn.Scope.current?.arrive()
            }
        case .refused:
            if offer.outboxID != nil, notice == Self.alreadyOnItsWay {
                tooLateToUndo = offer.outboxID
            }
        case .failed:
            break
        }
    }

    /// The reply box that is open and written in in the conversation in front, if one is.
    private var openQuickReplyBox: QuickReplyModel? {
        activeReader.quickReply.flatMap { $0.isOpen && $0.compose.isEditing ? $0 : nil }
    }

    /// Whether Undo of an action is a call to the mail server that changes
    /// nothing the next command acts on: that one is not held up for as long as the server takes.
    ///
    /// - Parameter offer: The action.
    /// - Returns: `false` for everything else.
    func waitsForServer(_ offer: UndoOffer) -> Bool {
        switch offer.kind {
        case .folderCreated:
            return !movesCursorBack(offer)
        case .folderRenamed, .folderMoved, .folderDeleted:
            return true
        case .labelsSorted, .move, .flag, .markedAllRead, .deletedForGood, .send, .remoteSender, .senderBlock, .senderAddress,
            .outgoingCancelled, .draftDiscarded, .themeRemoved, .ruleRemoved, .templateRemoved, .savedSearchRemoved,
            .unsubscribeEmail, .inviteAnswer, .snooze, .unsnooze, .scheduledSend, .done, .savedFiles, .copied:
            return false
        }
    }

    /// Carry out `takeBack`.
    ///
    /// - Parameters:
    ///   - request: What to take back.
    ///   - answer: What the core said, when it was asked already.
    /// - Returns: What became of it.
    private func outcome(of request: UndoRequest, answer: TimedUndoAnswer) async -> UndoOutcome {
        switch request.offer.kind {
        case .move(let actions, let messageID):
            return await undoAction(actions, messageID: messageID, since: request.choice)
        case .flag(let actions, let messageID):
            return await undoAction(actions, messageID: messageID, since: nil)
        case .markedAllRead(let batchID, let accountIDs):
            return await undoBatch(batchID, accountIDs: accountIDs)
        case .deletedForGood(_, let messageID, let accountIDs):
            return await showBatchUndone(answer, accountIDs: accountIDs, reselecting: messageID, since: request.choice)
        case .send:
            return .of(await showSendUndone(answer: answer))
        case .remoteSender(let address):
            return .of(await restoreRemoteSender(address))
        case .senderBlock(let address, let wasBlocked, _):
            return .of(await restoreSenderBlock(address, blocked: wasBlocked))
        case .senderAddress(let accountID, let removed):
            return .of(await restoreSenderAddress(removed, account: accountID))
        case .outgoingCancelled(let draftID, let accountID):
            return .of(await sendCancelledAgain(draftID: draftID, accountID: accountID))
        case .draftDiscarded(let draftID):
            return .of(await restoreDiscardedDraft(draftID))
        case .themeRemoved(let removed):
            return .of(restoreTheme(removed))
        case .ruleRemoved(let removed):
            return await restoreRule(removed, of: request.offer, isFromSettings: request.isFromSettings)
        case .templateRemoved(let removed):
            return .of(await restoreTemplate(removed))
        case .savedSearchRemoved(let removed):
            return .of(await restoreSavedSearch(removed))
        case .unsubscribeEmail(_, let sender):
            return .of(await showUnsubscribeUndone(sender: sender, answer: answer))
        case .inviteAnswer(_, let messageID, _):
            return .of(await showInviteAnswerUndone(messageID: messageID, answer: answer))
        case .snooze(let threadIDs):
            return .of(await undoSnooze(threadIDs: threadIDs))
        case .unsnooze(let records):
            return .of(await undoUnsnooze(records))
        case .scheduledSend:
            return .of(await showScheduledSendUndone(answer: answer))
        case .folderCreated(let accountID, let mailboxID, let name, let isLabel):
            return .of(await undoFolderCreated(accountID: accountID, mailboxID: mailboxID, name: name, isLabel: isLabel))
        case .folderRenamed(let accountID, let mailboxID, let path, let from, let to):
            await undoFolderRenamed(accountID: accountID, mailboxID: mailboxID, path: path, from: from, to: to)
            return .takenBack
        case .folderMoved(let moved):
            await undoFolderMoved(moved)
            return .takenBack
        case .labelsSorted(let accountID, let order):
            undoLabelsSorted(accountID: accountID, order: order)
            return .takenBack
        case .folderDeleted(let deleted):
            await undoFolderDeleted(deleted)
            return .takenBack
        case .done, .savedFiles, .copied:
            // Nothing to take back: the bar only said that something was done.
            return .takenBack
        }
    }

    /// Undo queued moves or flag changes: one with `undo`, a conversation's
    /// with a single `undoAll`.
    ///
    /// - Parameters:
    ///   - actions: The core's actions.
    ///   - messageID: The row it changed.
    ///   - choice: `UserChoices.inList` when Undo was asked for: the row is
    ///     opened again (it came back to the list) unless something else was
    ///     chosen since; `nil` leaves the cursor alone. When only others of
    ///     the group came back, the first of those is opened.
    /// - Returns: What became of it: `.failed` when an error changed
    ///   nothing, `.refused` when some or all of it came too late.
    private func undoAction(_ actions: UndoOffer.Actions, messageID: UInt64, since choice: Int?) async -> UndoOutcome {
        let service: MailService = self.service
        do {
            let undone: Bool = try await Background.run {
                switch actions {
                case .single(let id):
                    return try service.undo(actionId: id)
                case .group(let ids):
                    return try service.undoAll(actionIds: ids)
                }
            }
            if !undone, case .single = actions {
                notice = Self.tooLateToUndo
                return .refused
            }
            if undone {
                list.forgetMoves(by: actions.ids)
            }
            // Of a conversation the rest may have come back.
            await refreshAfterChange()
            let returned: UInt64? = undone ? messageID : list.forgetReturnedMoves(by: actions.ids, of: messageID)
            var opening: CursorMove = .nothing
            if let choice, choice == choices.inList, let returned, list.rows.contains(where: { $0.id == returned }) {
                opening = beginShow(returned, markRead: false, isChoice: false)
            } else if list.selectedID == messageID, let row = list.selectedRow {
                reader.refresh(row)
            }
            if undone {
                undoArrived()
            } else {
                // Opening the row took the last notice away.
                notice = Self.tooLateToUndo
            }
            await finish(opening)
            return undone ? .takenBack : .refused
        } catch {
            notice = "Undo failed: \(ErrorText.describe(error))"
            return .failed
        }
    }

    /// The cursor is where Undo puts it, unless the list could not be read again.
    func undoArrived() {
        if list.loadError == nil {
            CommandTurn.Scope.current?.arrive()
        }
    }

    /// Show a notice about a failure that can be solved.
    ///
    /// - Parameters:
    ///   - text: The notice.
    ///   - failure: The failure, for `withdrawNotice(about:)`.
    func report(_ text: String, about failure: UUID) {
        notice = text
        noticeSource = failure
    }

    /// Take a failure's notice away once it is solved; any other notice
    /// stays, also one with the same words.
    ///
    /// - Parameter failure: The failure.
    func withdrawNotice(about failure: UUID) {
        if noticeSource == failure {
            notice = nil
        }
    }

    /// Reload the sidebar counts, the visible list, keeping the selection,
    /// and the open conversations.
    func refreshAfterChange() async {
        labelRevision += 1
        spotlight.schedule()
        await sidebar.load()
        await list.reload()
        if let row = list.selectedRow {
            reader.refresh(row)
        } else if reader.state.row != nil {
            reader.clear(isChoice: false)
        }
        await refreshOpenConversations()
    }
}
