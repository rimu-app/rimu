import AppKit
import RimuCore
import WebKit

/// Development aid: lets the app photograph its own window.
///
/// Such a run is kept apart from the app in daily use (`SnapshotMode`,
/// `LaunchSteps.snapshot`): it needs `RIMU_DATA` and refuses the app's own
/// data directory, starts with empty preferences in memory, reads no
/// credentials and starts no service, whatever is set or queued.
///
/// With `RIMU_SNAPSHOT_DIR` set, the app waits for the window to settle,
/// saves a picture of it, types the keys in `RIMU_SNAPSHOT_KEYS` (for example
/// `j` to open the first message), saves a second picture and one of the
/// message web view, then quits. The app draws itself, so no screen-recording
/// permission is involved. Used to check layout without a person at the Mac.
/// `RIMU_SNAPSHOT_APPEARANCE=dark` (or `light`) forces the appearance first,
/// so both modes can be photographed. In the keys, `↓`, `↑`, `→` and `←`
/// type the arrow keys, `⎋` Esc, and `⌘` holds Command for the next key (`⌘2`, `⌘w`).
/// `RIMU_SNAPSHOT_KEYMAP=appleMail` (or `outlook`, `gmail`) switches the
/// shortcut preset for the pictures and puts the stored one back after them.
/// Every run also writes `5-menu-keys.txt`: the menu bar's key equivalents.
/// `RIMU_SNAPSHOT_SETTINGS=accounts` (or `shortcuts`, `appearance`,
/// `reading`, `notifications`) opens Settings on that pane before the keys, so it is
/// saved with the other windows; `RIMU_SNAPSHOT_REMOVE_DIALOG=1` then opens
/// the Remove dialog for the first account, `draft` as with a draft of it
/// open (it removes nothing; see `DialogSnapshotSample`).
/// `RIMU_SNAPSHOT_QUIT_DIALOG=1` shows the question a quit asks about a
/// draft that is not saved.
/// `RIMU_SNAPSHOT_GENERAL_MENU=account` (or `undo`, `quoted`, `reply`) opens that pop-up menu
/// of the General pane (with `RIMU_SNAPSHOT_SETTINGS=general`); `signature`
/// opens the signature's "In replies and forwards" menu of the selected
/// account (with `RIMU_SNAPSHOT_SETTINGS=accounts`).
/// `translate-to`, `add-language` and `add-always-language` open the Translation pane's menus
/// (with `RIMU_SNAPSHOT_SETTINGS=translation`).
/// `RIMU_SNAPSHOT_READING_MENU=font` (or `size`) opens the Reading pane's
/// "Email font" (or "Email text size") menu (with `RIMU_SNAPSHOT_SETTINGS=reading`).
/// `RIMU_SNAPSHOT_SIMPLIFY=1` shows the open messages simplified after the
/// keys, as their "Simplify" button does; `RIMU_SNAPSHOT_READING_STYLE=<family>:<size>`
/// (`Georgia:18`, `System:13`) draws mail in that font and size, in memory only.
/// `RIMU_SNAPSHOT_TRANSLATION=translate` presses the translation note's
/// first link on the shown message after the keys ("Translate", or
/// "Download and translate", which fetches the language's models into the
/// data directory) and waits for it; `downloading`, `translating` and
/// `failed` show the note in that state, in memory only (see
/// `TranslationSnapshotSample`).
/// `RIMU_SNAPSHOT_SEARCH_MODEL=off` (or `downloading`, `failed`, `on`) shows
/// the General pane's "Search by meaning" row in that state, in memory only
/// (`SearchModelSnapshotSample`).
/// `RIMU_SNAPSHOT_SETTINGS_SCROLL=bottom` scrolls the Settings pane to its
/// end before the pictures.
/// With `RIMU_SNAPSHOT_SETTINGS=rules`, `RIMU_SNAPSHOT_RULE_HOVER=<n>`,
/// `RIMU_SNAPSHOT_RULE_EDITOR=new` (or `sample`, `folder`, `edit`,
/// `edit:<n>`), `RIMU_SNAPSHOT_RULE_COUNT=<n>`,
/// `RIMU_SNAPSHOT_RULE_DRAG=<n>:<points>`,
/// `RIMU_SNAPSHOT_RULE_ROW_MENU=<n>:<x>:<y>[:up|down]`,
/// `RIMU_SNAPSHOT_RULE_MENU=<menu>[:<row>[:<highlighted>]]` and
/// `RIMU_SNAPSHOT_RULE_TOAST=removed` (or `failed`) show the Rules pane's
/// states, in memory only (see `RulesSnapshotSample`).
/// `RIMU_SNAPSHOT_SIGNATURE=<text>` sets every account's signature in the
/// data directory first (use it on a copy only), to show the quick reply's
/// "Add signature" checkbox.
/// `RIMU_SNAPSHOT_UNREAD=1` marks the list's first conversation unread in
/// the data directory before the keys (use it on a copy only).
/// `RIMU_SNAPSHOT_SIDEBAR=over-list` opens the sidebar over the list of a
/// small window (`RIMU_SNAPSHOT_WINDOW_SIZE=900x560`) after the keys.
/// `RIMU_SNAPSHOT_SORT_MENU=1` opens the search results' Sort menu after the keys.
/// `RIMU_SNAPSHOT_TABS_MENU=1` opens the All tabs menu after the keys.
/// `RIMU_SNAPSHOT_ALWAYS_SENDER=<address>` stores an always-load rule for
/// that sender in the data directory first (use it on a copy only).
/// `RIMU_SNAPSHOT_SPAM_TOAST=spam` (or `inbox`, `blocked`, `unblocked`)
/// shows the undo bar of "Move to Spam", "Not Spam" or a blocked sender
/// without changing anything (see `SpamSnapshotSample`).
/// `RIMU_SNAPSHOT_LATER=snooze-menu` (or `snooze-pick`, `snoozed-toast`,
/// `unsnoozed-toast`, `scheduled-toast`, `send-later-menu`,
/// `send-later-pick`, `outbox`) shows a state of "Snooze" or "Send Later"
/// without snoozing, scheduling or sending (see `LaterSnapshotSample`).
/// `RIMU_SNAPSHOT_UNSUBSCRIBE=link` (or `one-click`, `email`, `page`,
/// `hover`, `pressed`, `sending`, `failed`, `requested`, `request-sent`, `email-sent`) gives the open message an
/// "Unsubscribe" offer in memory and shows that state; nothing is sent
/// (see `UnsubscribeSnapshotSample`). `RIMU_SNAPSHOT_UNSUBSCRIBE_UNVERIFIED=1`
/// makes it the offer of a sender the mail provider did not confirm.
/// `RIMU_SNAPSHOT_INVITE=request` (or `repeating`, `allday`, `answered`,
/// `change-menu`, `updated`, `cancelled`, `readonly`, `toast-accepted`,
/// `toast-maybe`, `toast-declined`) gives the open message an invitation
/// card in memory and shows that state; nothing is sent or opened (see
/// `InviteSnapshotSample`).
/// `RIMU_SNAPSHOT_SIGNING=smime` (or `pgp`, `invalid`, `other-address`,
/// `untrusted`, `expired`, `no-key`, `unreadable`, `weak-hash`,
/// `future-date`, `expired-signature`, `no-key-history`, `key-not-good`,
/// each also with `-open` for its popover) gives the open message a
/// signature mark in memory (see
/// `SigningSnapshotSample`).
/// `RIMU_SNAPSHOT_ENCRYPTION=pgp` (or `smime`, each also with `-open`;
/// `pgp-signed`, `no-key`, `no-certificate`, `damaged`; and `keys`,
/// `passphrase`, `remove` for Settings › Accounts) shows a state of
/// encrypted mail in memory (see `EncryptionSnapshotSample`).
/// `RIMU_SNAPSHOT_SENDERS=many` (or `filtering`, `no-matches`, `short`)
/// fills Settings › Remote content's "ALWAYS LOAD FOR" with the Figma
/// sample senders and filter text, in memory only, after the keys (use it
/// with `RIMU_SNAPSHOT_SETTINGS="remote content"`; see
/// `RemoteSendersSnapshotSample`).
/// `RIMU_SNAPSHOT_ACTIVITY=1` opens the Activity window after the keys;
/// `RIMU_SNAPSHOT_ACTIVITY_SAMPLE=all` (or `errors`, `running`, `idle`,
/// `empty`) first fills the log, in memory only, with the Figma frame's
/// example rows for that state.
/// `RIMU_SNAPSHOT_ACTIVITY_SAMPLE=search-model` shows the search model's
/// download card and its two log rows; `undo-failed` shows Undos that had to
/// be given up, with their toast in the main window.
/// `RIMU_SNAPSHOT_ONBOARDING=other` opens Add Account on the "Other IMAP"
/// form with the frame's sample address and name (nothing is connected);
/// `gmail` on the Gmail form with its app-password guide, `gmail-refused`
/// and `gmail-refused-app-password` with Google's refusal under it, and
/// `google-fix` on "Sign in again" for a sample account that signs in with
/// Google, `switch-app-password` on the form that switches it to an app password,
/// `google-hosted` on the "Other IMAP" form with the notice for a domain
/// whose mail is Google's, `microsoft` on it for an outlook.com address
/// (sign-in with Microsoft offered), `microsoft-sign-in` on the Microsoft
/// step ("Sign in with Outlook"), `microsoft-waiting` and
/// `microsoft-refused` on its browser wait and its failure, `microsoft-fix`
/// on "Sign in again" for a sample account that signs in with Microsoft,
/// `edit-servers` on "Edit servers" for a sample password account, and
/// `welcome` on the welcome screen (see `OnboardingSnapshotSample`).
/// `RIMU_SNAPSHOT_FROM_MENU=1` opens a compose window with the Figma
/// sample accounts and addresses (in memory) and its From menu open.
/// `RIMU_SNAPSHOT_ADDRESSES=1` shows the sample addresses of the second
/// account (else the first) in Settings › Accounts (use it with
/// `RIMU_SNAPSHOT_SETTINGS=accounts`); `dialog` also opens Add address
/// (`dialog-empty` with nothing typed, so Add is disabled).
/// `RIMU_SNAPSHOT_OUTBOX=normal` (or `offline`, `empty`, `forward`, `unsigned`, `unencrypted`) shows the Outbox
/// with the Figma sample messages, in memory only.
/// `RIMU_SNAPSHOT_SIGN_OUTGOING=settings` (or `settings-menu`, `compose`,
/// `zen`, `quick`) shows signing outgoing mail in memory (see
/// `OutgoingSigningSnapshotSample`).
/// `RIMU_SNAPSHOT_ENCRYPT_OUTGOING=closed` (or another state) shows
/// encrypting outgoing mail in memory (see `OutgoingEncryptionSnapshotSample`).
/// `RIMU_SNAPSHOT_COMPOSE_FORWARD=1` opens a compose window with the Figma
/// forward of an HTML message (its "Forwarded original" card; see
/// `ForwardSnapshotSample`); nothing is saved or sent. `signed` instead of
/// `1` shows it signed at the very end (the signature under the card, "Add
/// signature" ticked) and `unsigned` the same with the box unticked; both
/// set the sending account's signature and its choices in the data
/// directory (use them on a copy only).
/// `RIMU_SNAPSHOT_ENCRYPTED_ORIGINAL=compose` (or `compose-included`,
/// `quick`, `quick-included`) shows an answer to encrypted mail with its
/// original left out or in, in memory (see `EncryptedOriginalSnapshotSample`).
/// `RIMU_SNAPSHOT_ZEN=reply` (or `reply-open`, `forward`, `forward-filled`,
/// `encrypted`) opens a compose window in Zen (see `ZenSnapshotSample`).
/// `RIMU_SNAPSHOT_TEMPLATES` and `RIMU_SNAPSHOT_COMPOSE_TEMPLATES` show the
/// Templates page, the template editor and the compose window's Templates
/// menu (see `TemplatesSnapshotSample`).
/// `RIMU_SNAPSHOT_COMPOSE_FORMATTING=1` opens a compose window with the Figma
/// "Compose, formatting toolbar" sample text (see `FormattingSnapshotSample`);
/// `preview` instead of `1` also turns its preview on.
/// `RIMU_SNAPSHOT_COMPOSE_IMAGE=1` (or `small`, `fit`, `menu`, `text-menu`) opens a
/// compose window with the Figma "Inline image size" sample: an inline image
/// with its size pop-ups, set to Small or Best fit, or with the image size menu open
/// from the attachment chip or from the text (see `ImageSizeSnapshotSample`).
/// `RIMU_SNAPSHOT_COMPOSE_REDUCE=menu` (or `ticked`, `attached`,
/// `attached-reduced`) opens a compose window with the Figma "Reduce image
/// file size" sample: the image size menu with "Reduce file size" off or
/// ticked, or an attached photo with its file size menu, at Original or
/// Reduced (see `ImageReductionSnapshotSample`).
/// `RIMU_SNAPSHOT_LABELS=collapsed` (or `open`, `parent-collapsed`) shows the
/// Figma "Account folders" sample labels (Clients, Clients/Acme, Invoices,
/// Receipts) under the second account (else the first), in memory only, with
/// the list closed, everything open, or Clients closed;
/// `virtual` adds "Alarm.com/[Notion]" and selects the "Alarm.com" parent,
/// which is not a label of its own (its list is empty: the samples hold no mail).
/// `RIMU_SNAPSHOT_FOLDERS=menu` (or `menu-role`, `menu-header`,
/// `menu-offline`, `naming`, `renaming`, `confirm`, `confirm-subfolders`,
/// `confirm-rules`, `toast-created`, `toast-renamed`, `toast-deleted`,
/// `toast-deleted-mail`, `failed`) shows a state of "35 · Folder management"
/// over the sample labels above (open, Invoices selected), in memory only:
/// nothing is created, renamed or deleted; `RIMU_SNAPSHOT_FOLDERS_KIND=label`
/// (Gmail wording, the default) or `folder` (other accounts; the default for
/// `menu-role`) picks the wording. `levels`, `levels-offline`, `ordered` (an
/// order of the user's own) and `move` (the picker for "Acme") show the
/// labels of Figma "Folder levels" instead
/// (see `FolderSnapshotSample`).
/// `RIMU_SNAPSHOT_CLICK_AT=<x>,<y>` clicks and `RIMU_SNAPSHOT_DRAG=<x>,<y>,<x>,<y>`
/// drags in the main window, held at its end unless `RIMU_SNAPSHOT_DROP=1`
/// (points from the top-left corner; see `MouseSnapshotSample`).
/// `RIMU_SNAPSHOT_QUICK_REPLY=<state>` puts the open conversation's quick
/// reply into a Figma "Quick reply · states" state after the keys (see
/// `QuickReplySnapshotSample.State`: `no-recipients`, `save-failed`, `discard`, …).
/// `RIMU_SNAPSHOT_VIM=<keys>` turns Vim mode on and types the keys into the
/// text the other variables opened (`⎋` is Esc: `⎋gg2d`); `on` types nothing.
/// `RIMU_SNAPSHOT_VIM_FOCUS=0` draws its cursor as without the keyboard.
/// `RIMU_SNAPSHOT_OUTGOING=undo` (or `sending`, `waiting`, `failed`,
/// `delivered`) shows a reply to the open conversation as its "Outgoing
/// message" row in that state after the keys, in memory only (`undo` also
/// shows the undo bar; `delivered` a collapsed message from you instead; see
/// `OutgoingSnapshotSample`).
/// `RIMU_SNAPSHOT_LOGOS=<directory>` stores the logo files there
/// (`<domain>.svg`, `.png`, `.ico`, …) in the data directory's logo cache
/// before the first picture (use it on a copy only; see `LogoSnapshotSample`),
/// so the list can show logos without the network.
/// `RIMU_SNAPSHOT_WINDOW_SIZE=1440x900` sizes the main window first;
/// `RIMU_SNAPSHOT_ORIGINAL=1` presses "Show Original" for every message of
/// the open conversation after the keys (in memory, like the button).
/// `RIMU_SNAPSHOT_TRACKERS=1` opens the open message's trackers popover,
/// `RIMU_SNAPSHOT_WHY=1` its (i) popover,
/// `RIMU_SNAPSHOT_REMOTE_POPOVER=1` the remote content popover of an
/// always-loaded sender's message,
/// `RIMU_SNAPSHOT_LINK_HOVER=<url>` shows the link destination label for
/// that address and `RIMU_SNAPSHOT_TRACKER_LIST=failed` marks the tracker
/// list's last check failed, in memory, after the keys (see
/// `TrackersSnapshotSample`). `RIMU_SNAPSHOT_ACTIVITY_SAMPLE=trackers` (or
/// `tracker-details`) fills the log with the tracker list rows; `meaning`
/// (or `meaning-paused`) shows indexing for search by meaning.
/// `RIMU_SNAPSHOT_LIVE=offline` (or `connecting`) reports the first
/// account's live connection as dropped (or reconnecting), in memory, after
/// the keys (see `LiveSnapshotSample`).
/// `RIMU_SNAPSHOT_SEARCH_SAMPLE=<typed>:<used>[,…]` marks the last third
/// of the shown search results as found by meaning alone and shows those
/// corrected words, in memory, after the keys (see `SearchSnapshotSample`);
/// `RIMU_SNAPSHOT_SEARCH_SORT=newest` first shows the results newest first.
/// `RIMU_SNAPSHOT_FIND=<words>` (or `<words>:<n>`) opens the find bar with
/// those words, at the nth match, after the keys (see `FindSnapshotSample`).
/// `RIMU_SNAPSHOT_MESSAGE_FILE=<path>` opens an .eml file in a message
/// window and `RIMU_SNAPSHOT_SOURCE=headers` (or `raw`) the source window
/// of that message, else of the open one (see `SourceSnapshotSample`).
/// `RIMU_SNAPSHOT_SAVE_ALL=<folder>` saves the open message's attachments
/// into a folder, for the toast (see `SaveAllSnapshotSample`).
/// `RIMU_SNAPSHOT_COPY_MARKDOWN=menu` opens the "More" menu of the open
/// conversation's last message, `palette` finds both commands, `toast`, `encrypted`, `header` and `failed` show the
/// toasts of "Copy as Markdown"; nothing is copied (see
/// `CopyMarkdownSnapshotSample`).
/// `RIMU_SNAPSHOT_DOUBLE_CLICK=1` double-clicks the first list row after
/// the keys, which opens its conversation in a message window (see
/// `MessageWindowSnapshotSample`).
/// `RIMU_SNAPSHOT_PRINT=message` (or `conversation`) prints the open
/// message or conversation after the keys, with no dialog, into
/// `print-message.pdf` or `print-conversation.pdf` in the snapshot folder;
/// `dialog` opens the system's print dialog for the open message instead
/// and saves its picture as `print-dialog.png` (nothing is printed).
/// `RIMU_SNAPSHOT_RIGHT_CLICK=<n>` right-clicks the list's row n (0 is the
/// first) after the keys, which opens its menu (see `RowMenuSnapshotSample`).
/// `RIMU_SNAPSHOT_MAILBOX_ACTION=mark-read` marks the shown mailbox read in
/// the data directory (use a copy) after the keys, for its toast; `trash`
/// shows the Trash, `empty-trash` and `delete` the questions before deleting
/// for good, `deleted` the toast after it (see `MailboxActionSnapshotSample`).
/// `RIMU_SNAPSHOT_QUICK_FILTER=unread` (or `starred`, `attachments`, or
/// several with commas) switches those quick filters of the mailbox list on
/// before the keys (see `QuickFilterSnapshotSample`).
/// `RIMU_SNAPSHOT_SAVED_SEARCH=save` (or `naming`, `opened`, `menu`,
/// `renaming`, `removed`) searches for `RIMU_SNAPSHOT_SAVED_QUERY` and shows
/// that state of the sidebar's saved searches, in memory, after the keys
/// (see `SavedSearchSnapshotSample`); `RIMU_SNAPSHOT_SAVED_KEYS=<keys>`
/// then types into the open name field (Return there stores the search in
/// the data directory for real).
/// `RIMU_SNAPSHOT_THEME=<name>`, `RIMU_SNAPSHOT_THEME_IMPORT=<file.json>`
/// and `RIMU_SNAPSHOT_THEME_FAILED=<file>` pick, import and fail a theme
/// (see `ThemeSnapshotSample.swift`).
/// `RIMU_SNAPSHOT_ACCOUNT_SHAPES=circle.blue,-,triangle.coral` shows shapes
/// in place of the accounts' icons, in sidebar order, in memory (see
/// `AccountShapeSnapshotSample.swift`).
/// `RIMU_SNAPSHOT_TEXT_SIZE=small` (or `default`, `large`, `larger`) sets the
/// text size for the run, in memory (see `TextSizeSnapshotSample.swift`).
/// `RIMU_SNAPSHOT_INCREASE_CONTRAST=1` draws the run as with the Mac's
/// Increase Contrast on, in memory; `RIMU_SNAPSHOT_THEME_FOCUS=1` gives the
/// active theme's card in Settings › Appearance keyboard focus (use it with
/// `RIMU_SNAPSHOT_SETTINGS=appearance`); `RIMU_SNAPSHOT_LIST_FOCUS=1` (or
/// `0`) draws the list's current row as with the list focused (or focus
/// elsewhere), since a snapshot app has no key window (see
/// `ContrastSnapshotSample.swift`).
/// `RIMU_SNAPSHOT_ATTACHMENT_WARNING=compose-hint` (or `compose-refused`,
/// `compose-schedule-refused`, `quick-hint`, `quick-refused`, `settings`)
/// shows a state of the missing attachment warning in memory, nothing sent
/// and the core not asked; `RIMU_SNAPSHOT_REDUCE_MOTION=1` draws a refusal
/// as with Reduce Motion on (see `AttachmentWarningSnapshotSample.swift`).
/// `RIMU_SNAPSHOT_RECOVERY=damaged` (or `damaged-no-backup`, `restoring`,
/// `failed`, `newer`, `disk`) starts on that recovery window without opening
/// the database (see `RecoverySnapshotSample`); `RIMU_SNAPSHOT_BACKUP=row`
/// (or `import`, `import-missing`, `exported`, `lost`, `failed`, with
/// `RIMU_SNAPSHOT_SETTINGS=general`; or `banner`, `recovered`, `recovered-without-account`) shows a state of backups in memory (see `BackupSnapshotSample`).
@MainActor
public enum DevSnapshot {
    /// Seconds to wait for launch, sync and rendering before each picture.
    private static let settleSeconds: Double = 6
    /// The window model, once the core is open (for the Settings hook).
    public static weak var model: AppModel?

    /// Whether a snapshot run forces the appearance (the saved theme then is not applied).
    ///
    /// - Parameter environment: The process environment.
    /// - Returns: `true` when `RIMU_SNAPSHOT_APPEARANCE` is set.
    public static func overridesAppearance(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment["RIMU_SNAPSHOT_APPEARANCE"] != nil
    }

    /// Start the snapshot run if the environment asks for one.
    ///
    /// - Parameter environment: The process environment.
    public static func runIfRequested(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let path: String = environment["RIMU_SNAPSHOT_DIR"], !path.isEmpty else { return }
        let directory: URL = URL(fileURLWithPath: path, isDirectory: true)
        let keys: String = environment["RIMU_SNAPSHOT_KEYS"] ?? ""
        NSApp.appearance = appearance(named: environment["RIMU_SNAPSHOT_APPEARANCE"])
        AttachmentWarningSnapshotSample.configure(environment: environment)
        Task { @MainActor in
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var restoreKeymap: (@MainActor () -> Void)?
            if let logos = environment["RIMU_SNAPSHOT_LOGOS"] {
                await LogoSnapshotSample.seed(from: logos)
            }
            try? await Task.sleep(for: .seconds(0.5))
            // The size of a picture is not the size the user left the window at.
            topLevelWindows.first?.setFrameAutosaveName("")
            TrackersSnapshotSample.sizeWindow(environment: environment)
            try? await Task.sleep(for: .seconds(settleSeconds))
            AccountShapeSnapshotSample.apply(environment: environment)
            if environment["RIMU_SNAPSHOT_ACCOUNT_SHAPES"] != nil {
                try? await Task.sleep(for: .seconds(0.5))
            }
            saveWindow(to: directory.appendingPathComponent("1-launch.png"))
            if let sender = environment["RIMU_SNAPSHOT_ALWAYS_SENDER"], let service = model?.service {
                _ = try? await Background.run { try service.setRemoteSender(address: sender, always: true) }
            }
            if let model, let signature = environment["RIMU_SNAPSHOT_SIGNATURE"] {
                for account: AccountInfo in model.sidebar.accounts {
                    _ = await model.updateAccount(account.id, displayName: account.displayName, signature: signature)
                }
            }
            if let model, let filters = environment["RIMU_SNAPSHOT_QUICK_FILTER"] {
                await QuickFilterSnapshotSample.apply(filters, to: model)
                try? await Task.sleep(for: .seconds(1))
            }
            if let model, environment["RIMU_SNAPSHOT_UNREAD"] == "1" {
                await UnreadSnapshotSample.markFirstConversationUnread(in: model)
                try? await Task.sleep(for: .seconds(1))
            }
            if let model, let addresses = environment["RIMU_SNAPSHOT_ADDRESSES"] {
                SenderAddressSnapshotSample.showAddresses(
                    in: model, dialog: addresses.hasPrefix("dialog"), empty: addresses == "dialog-empty")
            }
            if let model, let preset = environment["RIMU_SNAPSHOT_KEYMAP"].flatMap(KeymapPreset.init(rawValue:)) {
                // In memory only: the stored preference is put back after the pictures.
                let stored: KeymapPreset = model.keymap.preset
                model.keymap.preset = preset
                restoreKeymap = { model.keymap.preset = stored }
            }
            if vimKeys(environment: environment) != nil {
                model?.keymap.usesVimMode = true
            }
            if let model {
                DialogSnapshotSample.applyQuit(environment: environment, to: model)
            }
            if let name = environment["RIMU_SNAPSHOT_SETTINGS"], let pane = SettingsPane(snapshotName: name) {
                model?.settings.select(pane)
                if let model, pane == .rules {
                    await RulesSnapshotSample.apply(environment: environment, to: model)
                }
                if let model, pane == .templates {
                    TemplatesSnapshotSample.apply(environment: environment, to: model)
                }
                if let model {
                    DialogSnapshotSample.applyRemoval(environment: environment, to: model)
                    SearchModelSnapshotSample.apply(environment: environment, to: model)
                    await BackupSnapshotSample.apply(environment: environment, to: model)
                }
                switch environment["RIMU_SNAPSHOT_GENERAL_MENU"] {
                case "account":
                    model?.toggleGeneralMenu(.newMailAccount)
                    model?.settings.highlightGeneralMenuRow(1)
                case "undo":
                    model?.toggleGeneralMenu(.undoSend)
                case "quoted":
                    model?.toggleGeneralMenu(.quotedMessages)
                case "reply":
                    model?.toggleGeneralMenu(.replyEditor)
                    model?.settings.highlightGeneralMenuRow(2)
                case "signature":
                    if let selected = model?.settings.selectedAccountID ?? model?.sidebar.accounts.first?.id {
                        model?.toggleGeneralMenu(.signaturePosition(accountID: selected))
                        model?.settings.highlightGeneralMenuRow(1)
                    }
                case "translate-to":
                    model?.toggleGeneralMenu(.translateTo)
                case "add-language":
                    model?.toggleGeneralMenu(.addReadLanguage)
                case "add-always-language":
                    model?.toggleGeneralMenu(.addAlwaysLanguage)
                default:
                    // Any other value, or none: no menu is opened.
                    break
                }
                switch environment["RIMU_SNAPSHOT_READING_MENU"] {
                case "font":
                    model?.toggleGeneralMenu(.emailFont)
                case "size":
                    model?.toggleGeneralMenu(.textSize)
                default:
                    // Any other value, or none: no menu is opened.
                    break
                }
                openSettings()
                try? await Task.sleep(for: .seconds(2))
                if environment["RIMU_SNAPSHOT_SETTINGS_SCROLL"] == "bottom" {
                    scrollSettingsToBottom()
                    try? await Task.sleep(for: .seconds(0.5))
                }
            }
            for press: KeyPress in keyPresses(from: keys) {
                send(press)
                try? await Task.sleep(for: .seconds(0.5))
            }
            if environment["RIMU_SNAPSHOT_SIDEBAR"] == "over-list" {
                model?.columns.revealSidebar()
            }
            if environment["RIMU_SNAPSHOT_TABS_MENU"] == "1" {
                model?.tabs.openMenu()
            }
            if environment["RIMU_SNAPSHOT_SORT_MENU"] == "1" {
                model?.toggleSortMenu()
            }
            if let model, environment["RIMU_SNAPSHOT_SETTINGS"] == nil {
                await BackupSnapshotSample.apply(environment: environment, to: model)
            }
            if let model, let state = environment["RIMU_SNAPSHOT_OUTBOX"] {
                await OutboxSnapshotSample.show(state, in: model)
            }
            if let model, let forward = environment["RIMU_SNAPSHOT_COMPOSE_FORWARD"],
                ["1", "signed", "unsigned"].contains(forward)
            {
                await ForwardSnapshotSample.openCompose(
                    in: model, signedAtEnd: forward != "1", addsSignature: forward != "unsigned")
                try? await Task.sleep(for: .seconds(1))
            }
            if let model, let name = environment["RIMU_SNAPSHOT_ENCRYPTED_ORIGINAL"],
                let state = EncryptedOriginalSnapshotSample.State(rawValue: name)
            {
                await EncryptedOriginalSnapshotSample.show(state, in: model)
                try? await Task.sleep(for: .seconds(1))
            }
            if let model, let name = environment["RIMU_SNAPSHOT_ZEN"], let state = ZenSnapshotSample.State(rawValue: name) {
                await ZenSnapshotSample.show(state, in: model)
                try? await Task.sleep(for: .seconds(1))
            }
            if let model, let formatting = environment["RIMU_SNAPSHOT_COMPOSE_FORMATTING"],
                formatting == "1" || formatting == "preview"
            {
                FormattingSnapshotSample.openCompose(in: model, preview: formatting == "preview")
                try? await Task.sleep(for: .seconds(formatting == "preview" ? 2 : 1))
            }
            if let model, let name = environment["RIMU_SNAPSHOT_COMPOSE_IMAGE"],
                let state = ImageSizeSnapshotSample.State(rawValue: name)
            {
                await ImageSizeSnapshotSample.openCompose(state, in: model)
                try? await Task.sleep(for: .seconds(2))
            }
            if let model, let name = environment["RIMU_SNAPSHOT_COMPOSE_REDUCE"],
                let state = ImageReductionSnapshotSample.State(rawValue: name)
            {
                await ImageReductionSnapshotSample.openCompose(state, in: model)
                try? await Task.sleep(for: .seconds(2))
            }
            if let model, let templates = environment["RIMU_SNAPSHOT_COMPOSE_TEMPLATES"] {
                TemplatesSnapshotSample.openComposeMenu(in: model, empty: templates == "empty")
                try? await Task.sleep(for: .seconds(1))
            }
            if let model, environment["RIMU_SNAPSHOT_FROM_MENU"] == "1" {
                SenderAddressSnapshotSample.openFromMenu(in: model)
                try? await Task.sleep(for: .seconds(1))
            }
            if let model, let name = environment["RIMU_SNAPSHOT_ONBOARDING"],
                let state = OnboardingSnapshotSample.State(rawValue: name)
            {
                OnboardingSnapshotSample.show(state, in: model)
                try? await Task.sleep(for: .seconds(1))
            }
            if let model, let name = environment["RIMU_SNAPSHOT_QUICK_REPLY"],
                let state = QuickReplySnapshotSample.State(name: name)
            {
                await QuickReplySnapshotSample.show(state, in: model)
            }
            if let typed = vimKeys(environment: environment), !typed.isEmpty {
                await typeIntoText(typed)
            }
            if let model, let name = environment["RIMU_SNAPSHOT_OUTGOING"],
                let state = OutgoingSnapshotSample.State(name: name)
            {
                OutgoingSnapshotSample.show(
                    state, in: model, settleSeconds: Double(environment["RIMU_SNAPSHOT_SETTLE"] ?? "") ?? settleSeconds)
            }
            if let model, let labels = environment["RIMU_SNAPSHOT_LABELS"] {
                await showSampleLabels(labels, in: model)
            }
            if let model, environment["RIMU_SNAPSHOT_SEARCH_SORT"] == "newest" {
                await model.chooseSort(.newestFirst)
            }
            if let model, let sample = environment["RIMU_SNAPSHOT_SEARCH_SAMPLE"] {
                SearchSnapshotSample.apply(sample, to: model)
            }
            if let model, let words = environment["RIMU_SNAPSHOT_FIND"] {
                await FindSnapshotSample.show(words, in: model)
            }
            if let model {
                await SavedSearchSnapshotSample.apply(environment: environment, to: model)
            }
            if let typed = environment["RIMU_SNAPSHOT_SAVED_KEYS"] {
                // Typed into the saved search's name field once it has the keyboard.
                try? await Task.sleep(for: .seconds(1))
                for press: KeyPress in keyPresses(from: typed) {
                    send(press)
                    try? await Task.sleep(for: .seconds(0.5))
                }
            }
            if let font = environment["RIMU_SNAPSHOT_READING_STYLE"] {
                let parts: [Substring] = font.split(separator: ":", maxSplits: 1)
                let family: String? = parts.first.map(String.init).flatMap { $0 == "System" ? nil : $0 }
                let size: Int = parts.count > 1 ? Int(parts[1]) ?? ReadingSettings.defaultTextSize : ReadingSettings.defaultTextSize
                ActiveReadingStyle.shared.apply(ReadingStyle(fontFamily: family, textSize: size))
            }
            if let model, environment["RIMU_SNAPSHOT_SIMPLIFY"] == "1" {
                for message in model.reader.state.messages where !model.simplified.isSimplified(message.id) {
                    model.simplified.toggle(message.id)
                    await model.reader.renderAgain(message.id)
                }
            }
            if let model, environment["RIMU_SNAPSHOT_ORIGINAL"] == "1" {
                for message in model.reader.state.messages where !model.originals.showsOriginal(message.id) {
                    model.originals.toggle(message.id)
                }
            }
            if let model {
                await TranslationSnapshotSample.apply(environment: environment, to: model)
            }
            if let model {
                TrackersSnapshotSample.apply(environment: environment, to: model)
            }
            if let model {
                LiveSnapshotSample.apply(environment: environment, to: model)
            }
            if let model {
                SpamSnapshotSample.apply(environment: environment, to: model)
            }
            if let model {
                await LaterSnapshotSample.apply(environment: environment, to: model)
            }
            if let model {
                await AttachmentWarningSnapshotSample.apply(environment: environment, to: model)
            }
            if let model {
                UnsubscribeSnapshotSample.apply(environment: environment, to: model)
            }
            if let model {
                InviteSnapshotSample.apply(environment: environment, to: model)
            }
            if let model {
                SigningSnapshotSample.apply(environment: environment, to: model)
            }
            if let model {
                EncryptionSnapshotSample.apply(environment: environment, to: model)
            }
            if let model {
                await OutgoingSigningSnapshotSample.apply(environment: environment, to: model)
                await OutgoingEncryptionSnapshotSample.apply(environment: environment, to: model)
            }
            if let model, let name = environment["RIMU_SNAPSHOT_SENDERS"],
               let state = RemoteSendersSnapshotSample.State(name: name) {
                await RemoteSendersSnapshotSample.show(state, in: model.remoteSenders)
            }
            if let model, let sample = activitySample(environment: environment) {
                ActivitySnapshotSample.apply(sample, to: model)
            }
            if environment["RIMU_SNAPSHOT_ACTIVITY"] == "1" {
                await model?.perform(.showActivity)
            }
            MessageWindowSnapshotSample.apply(environment: environment, to: topLevelWindows.first)
            if let model {
                await SourceSnapshotSample.apply(environment: environment, to: model)
            }
            if let model {
                await SaveAllSnapshotSample.apply(environment: environment, to: model)
            }
            if let model {
                CopyMarkdownSnapshotSample.apply(environment: environment, to: model)
            }
            if let model {
                await FolderSnapshotSample.apply(environment: environment, to: model)
            }
            if let model {
                await MailboxActionSnapshotSample.apply(environment: environment, to: model)
            }
            await RowMenuSnapshotSample.apply(environment: environment, to: topLevelWindows.first)
            await MouseSnapshotSample.apply(environment: environment, to: topLevelWindows.first)
            // `RIMU_SNAPSHOT_SETTLE` shortens the last wait, for example to catch
            // the undo bar before its 5 s window closes.
            try? await Task.sleep(for: .seconds(Double(environment["RIMU_SNAPSHOT_SETTLE"] ?? "") ?? settleSeconds))
            saveWindow(to: directory.appendingPathComponent("2-after-keys.png"))
            if let scope = printScope(environment: environment) {
                await model?.printOpen(scope)
            } else if environment["RIMU_SNAPSHOT_PRINT"] == "dialog" {
                // Not awaited: the print ends only when the dialog is answered.
                Task { @MainActor in await model?.printOpen(.message) }
                try? await Task.sleep(for: .seconds(4))
                if let host = topLevelWindows.first, let sheet = host.attachedSheet {
                    if let bitmap = WindowPicture.bitmap(of: sheet) {
                        try? bitmap.representation(using: .png, properties: [:])?.write(
                            to: directory.appendingPathComponent("print-dialog.png"))
                    }
                    // Cancel the dialog, so the app can quit.
                    host.endSheet(sheet, returnCode: .cancel)
                }
            }
            await saveWebView(to: directory.appendingPathComponent("3-message-body.png"))
            await saveOtherWebViews(to: directory)
            saveOtherWindows(to: directory)
            try? menuKeys().write(to: directory.appendingPathComponent("5-menu-keys.txt"), atomically: true, encoding: .utf8)
            restoreKeymap?()
            // Quit from the run loop, not from inside this task: the delegate saves
            // drafts asynchronously before quitting, and those main-actor jobs cannot
            // run while a main-actor task is blocked inside `terminate`.
            RunLoop.main.perform {
                // The run loop runs this on the main thread.
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
        }
    }

    /// The menu bar's items that have a key equivalent, one per line
    /// ("Message > Reply\t⌘R"), so a snapshot run shows which keys the menus carry.
    ///
    /// - Returns: The lines, in menu order.
    static func menuKeys() -> String {
        /// Collect the lines of a menu and its submenus.
        func lines(of menu: NSMenu, path: String) -> [String] {
            // What AppKit does before it looks for a key equivalent or opens the menu.
            menu.update()
            return menu.items.flatMap { item -> [String] in
                let here: String = path.isEmpty ? item.title : "\(path) > \(item.title)"
                var found: [String] = []
                if !item.keyEquivalent.isEmpty {
                    let chord: KeyChord? = KeyChord(characters: item.keyEquivalent, flags: item.keyEquivalentModifierMask)
                    found.append("\(here)\t\(chord?.label ?? item.keyEquivalent)")
                }
                if let submenu = item.submenu {
                    found.append(contentsOf: lines(of: submenu, path: here))
                }
                return found
            }
        }
        return NSApp.mainMenu.map { lines(of: $0, path: "").joined(separator: "\n") } ?? ""
    }

    /// Show the Figma sample labels under an account (in memory only).
    ///
    /// - Parameters:
    ///   - state: "collapsed", "open", "parent-collapsed", "virtual" or "levels".
    ///   - model: The window model.
    static func showSampleLabels(_ state: String, in model: AppModel) async {
        let accounts: [AccountInfo] = model.sidebar.accounts
        guard let account = accounts.dropFirst().first ?? accounts.first else {
            return
        }
        if state == "levels" {
            showLevels(accountID: account.id, in: model)
            return
        }
        var names: [(Int64, String)] = [(-1, "Clients"), (-2, "Clients/Acme"), (-3, "Invoices"), (-4, "Receipts")]
        let virtual: Bool = state == "virtual"
        if virtual {
            names.append((-5, "Alarm.com/[Notion]"))
        }
        let folders: [MailboxInfo] = names.map { id, name in
            MailboxInfo(id: id, accountId: account.id, name: name, kind: .folder, total: 0, unread: 0)
        }
        let parent: SidebarSelection = .labelGroup(accountID: account.id, path: "Alarm.com")
        model.sidebar.showForSnapshot(
            folders: folders, accountID: account.id, listOpen: state != "collapsed",
            closedLabels: state == "parent-collapsed" ? ["Clients"] : [],
            selection: virtual ? parent : .mailbox(id: -3))
        if virtual {
            await model.select(parent)
        }
    }

    /// Show the labels of Figma "Folder levels" under an account, "Suppliers" closed (in memory only).
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - model: The window model.
    private static func showLevels(accountID: Int64, in model: AppModel) {
        let labels: [(Int64, String, UInt32)] = [
            (-1, "Clients", 9), (-2, "Clients/Acme", 4), (-6, "Clients/Acme/Contracts", 0), (-4, "Receipts", 0),
            (-7, "Suppliers", 2), (-8, "Suppliers/Paid", 0),
        ]
        model.sidebar.showForSnapshot(
            folders: labels.map { id, name, unread in
                MailboxInfo(id: id, accountId: accountID, name: name, kind: .folder, total: 0, unread: unread)
            },
            accountID: accountID, listOpen: true, closedLabels: ["Suppliers"], selection: model.sidebar.selection)
    }

    /// The sample state `RIMU_SNAPSHOT_ACTIVITY_SAMPLE` asks for, if any.
    ///
    /// - Parameter environment: The process environment.
    /// - Returns: The state, or `nil` when unset or unknown.
    public static func activitySample(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ActivitySnapshotSample.State? {
        environment["RIMU_SNAPSHOT_ACTIVITY_SAMPLE"].flatMap(ActivitySnapshotSample.State.init(name:))
    }

    /// Open the Settings window through the app menu's "Settings…" item (⌘,).
    private static func openSettings() {
        SettingsOpener.open()
    }

    /// Scroll the open Settings pane to its end, so rows below the fold
    /// (the signature options under a long account) are photographed.
    private static func scrollSettingsToBottom() {
        for window: NSWindow in topLevelWindows.dropFirst() {
            guard let scroll: NSScrollView = tallestScrollView(in: window.contentView), let document = scroll.documentView
            else { continue }
            let bottom: CGFloat = max(document.frame.height - scroll.contentView.bounds.height, 0)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? bottom : 0))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    /// The tallest scroll view under a view (a pane's own, not a text editor's).
    ///
    /// - Parameter view: Where to look.
    /// - Returns: The scroll view, or `nil` when there is none.
    private static func tallestScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else {
            return nil
        }
        var found: [NSScrollView] = []
        var queue: [NSView] = [view]
        while let next = queue.popLast() {
            if let scroll = next as? NSScrollView {
                found.append(scroll)
            }
            queue.append(contentsOf: next.subviews)
        }
        return found.max { $0.frame.height < $1.frame.height }
    }

    /// The forced appearance for a name.
    ///
    /// - Parameter name: "dark", "light", or anything else for the system's.
    /// - Returns: The appearance, or `nil` to follow the system.
    static func appearance(named name: String?) -> NSAppearance? {
        switch name?.lowercased() {
        case "dark":
            return NSAppearance(named: .darkAqua)
        case "light":
            return NSAppearance(named: .aqua)
        default:
            // Deliberate fallback: unset or unknown values follow the system.
            return nil
        }
    }

    /// The visible windows that are not another window's child (a child, such
    /// as the recipient suggestions panel, is drawn into its parent's picture).
    private static var topLevelWindows: [NSWindow] {
        NSApp.windows.filter { $0.isVisible && $0.parent == nil }
    }

    /// Save a picture of the main window's content (with its child windows).
    ///
    /// - Parameter url: Where to write the PNG.
    private static func saveWindow(to url: URL) {
        guard let window: NSWindow = topLevelWindows.first, let bitmap: NSBitmapImageRep = WindowPicture.bitmap(of: window)
        else { return }
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// Save every other visible window (for example a compose window opened
    /// with `c` in the keys) as `4-window-<n>.png`, each with its child windows.
    ///
    /// - Parameter directory: Where to write the PNGs.
    private static func saveOtherWindows(to directory: URL) {
        for (index, window) in topLevelWindows.dropFirst().enumerated() {
            guard let bitmap: NSBitmapImageRep = WindowPicture.bitmap(of: window) else { continue }
            try? bitmap.representation(using: .png, properties: [:])?.write(
                to: directory.appendingPathComponent("4-window-\(index + 1).png"))
        }
    }

    /// Save a picture of the message web view, which draws out of process
    /// and so is missing from the window picture.
    ///
    /// - Parameter url: Where to write the PNG.
    private static func saveWebView(to url: URL) async {
        guard let root: NSView = NSApp.windows.first(where: { $0.isVisible })?.contentView,
            let webView: WKWebView = firstWebView(in: root)
        else { return }
        let image: NSImage? = try? await webView.takeSnapshot(configuration: nil)
        guard let tiff: Data = image?.tiffRepresentation, let bitmap: NSBitmapImageRep = NSBitmapImageRep(data: tiff) else {
            return
        }
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// Save every web view of every visible window as `5-web-<n>.png` (and
    /// their frames, one line each, as `5-web-frames.txt`), in
    /// window and view order (for example the forwarded original under an
    /// Outbox message's own text, or the one in a compose window's card):
    /// web views draw out of process and are missing from the window pictures.
    ///
    /// - Parameter directory: Where to write the PNGs.
    private static func saveOtherWebViews(to directory: URL) async {
        let webViews: [WKWebView] = NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(webViews(in:))
        // Where each one sits in its window's picture (points from the top
        // left: x y width height), so a picture can be laid over the window's.
        let frames: [String] = webViews.map { webView in
            let frame: CGRect = webView.convert(webView.bounds, to: nil)
            let top: CGFloat = (webView.window?.contentView?.bounds.height ?? frame.maxY) - frame.maxY
            return "\(Int(frame.minX.rounded())) \(Int(top.rounded())) \(Int(frame.width.rounded())) \(Int(frame.height.rounded()))"
        }
        try? frames.joined(separator: "\n").write(
            to: directory.appendingPathComponent("5-web-frames.txt"), atomically: true, encoding: .utf8)
        for (index, webView) in webViews.enumerated() {
            let image: NSImage? = try? await webView.takeSnapshot(configuration: nil)
            guard let tiff: Data = image?.tiffRepresentation, let bitmap: NSBitmapImageRep = NSBitmapImageRep(data: tiff)
            else { continue }
            try? bitmap.representation(using: .png, properties: [:])?.write(
                to: directory.appendingPathComponent("5-web-\(index + 1).png"))
        }
    }

    /// Every web view below a view, in view order.
    ///
    /// - Parameter view: The root to search.
    /// - Returns: The web views.
    private static func webViews(in view: NSView) -> [WKWebView] {
        if let webView: WKWebView = view as? WKWebView { return [webView] }
        return view.subviews.flatMap(webViews(in:))
    }

    /// Find the first web view below a view.
    ///
    /// - Parameter view: The root to search.
    /// - Returns: The web view, or `nil`.
    private static func firstWebView(in view: NSView) -> WKWebView? {
        if let webView: WKWebView = view as? WKWebView { return webView }
        for child: NSView in view.subviews {
            if let found: WKWebView = firstWebView(in: child) { return found }
        }
        return nil
    }

    /// One key press to type: its characters, modifiers and virtual key code.
    struct KeyPress: Equatable {
        /// The characters the key produces.
        let characters: String
        /// The modifier flags held.
        let modifiers: NSEvent.ModifierFlags
        /// The virtual key code (0 where the app does not look at it).
        let keyCode: UInt16
    }

    /// The print a snapshot run asks for with `RIMU_SNAPSHOT_PRINT`.
    ///
    /// - Parameter environment: The process environment.
    /// - Returns: The scope, or `nil` when no print is asked for.
    static func printScope(environment: [String: String] = ProcessInfo.processInfo.environment) -> PrintScope? {
        switch environment["RIMU_SNAPSHOT_PRINT"] {
        case "message":
            return .message
        case "conversation":
            return .conversation
        default:
            // Any other value, or none: nothing is printed.
            return nil
        }
    }

    /// Where a snapshot run's print goes: a PDF in the snapshot folder.
    ///
    /// - Parameter environment: The process environment.
    /// - Returns: The file, or `nil` outside a snapshot run that prints (the dialog is used).
    public static func printDestination(environment: [String: String] = ProcessInfo.processInfo.environment)
        -> WebMessagePrinter.Destination?
    {
        guard let path: String = environment["RIMU_SNAPSHOT_DIR"], !path.isEmpty,
            let scope = printScope(environment: environment)
        else {
            return nil
        }
        let name: String
        switch scope {
        case .message:
            name = "print-message.pdf"
        case .conversation:
            name = "print-conversation.pdf"
        }
        return .file(URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(name))
    }

    /// Split the snapshot keys into presses: `↓`/`↑` are the arrow keys,
    /// `⌘` holds Command for the following key, anything else is typed as is.
    ///
    /// - Parameter keys: The `RIMU_SNAPSHOT_KEYS` text.
    /// - Returns: The presses in order.
    static func keyPresses(from keys: String) -> [KeyPress] {
        var presses: [KeyPress] = []
        var command: Bool = false
        for key: Character in keys {
            switch key {
            case "⌘":
                command = true
                continue
            case "↓":
                presses.append(KeyPress(characters: "\u{F701}", modifiers: [.function, .numericPad], keyCode: 125))
            case "↑":
                presses.append(KeyPress(characters: "\u{F700}", modifiers: [.function, .numericPad], keyCode: 126))
            case "→":
                presses.append(KeyPress(characters: "\u{F703}", modifiers: [.function, .numericPad], keyCode: 124))
            case "⎋":
                presses.append(KeyPress(characters: "\u{1B}", modifiers: [], keyCode: 53))
            case "←":
                presses.append(KeyPress(characters: "\u{F702}", modifiers: [.function, .numericPad], keyCode: 123))
            default:
                // Deliberate fallback: every other character is typed as itself. `⌘.` is matched by
                // its key's position under a layout without Latin letters, so it has its key code.
                presses.append(
                    KeyPress(characters: String(key), modifiers: command ? [.command] : [], keyCode: key == "." ? 47 : 0))
            }
            command = false
        }
        return presses
    }

    /// Deliver one key press to a window, as if typed.
    ///
    /// - Parameters:
    ///   - press: The key press.
    ///   - window: The window; `nil` for the key window (a compose window
    ///     once `c` opened one), else the main window.
    static func send(_ press: KeyPress, to window: NSWindow? = nil) {
        guard let window: NSWindow = window ?? NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }) else { return }
        for type: NSEvent.EventType in [.keyDown, .keyUp] {
            if let event: NSEvent = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: press.modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: press.characters,
                charactersIgnoringModifiers: press.characters, isARepeat: false, keyCode: press.keyCode)
            {
                window.makeKeyAndOrderFront(nil)
                NSApp.sendEvent(event)
            }
        }
    }
}
