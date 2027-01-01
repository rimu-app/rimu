//! Swift bindings for the Rimu core.
//!
//! One object, [`Rimu`], wraps the core. Every method blocks, so the app
//! calls them off the main thread. The UI never sees SQLite, files or
//! sockets: it asks for rows and bodies, issues actions, and triggers sync.

mod account_work;
mod address_counts;
mod attached_files;
mod attachment_mention;
mod backup;
mod batches;
mod copied_markdown;
mod deletions;
mod encrypted_mail;
mod error;
mod folders;
mod garbled_text;
mod index_refill;
mod invite;
mod left_drafts;
mod logos;
mod lost_undos;
mod message_source;
mod oauth_sources;
mod open_items;
mod outgoing_encryption;
mod outgoing_signing;
mod pasted_html;
mod recipient_name;
mod rules;
mod saved_searches;
mod scans;
mod scheduled_send;
mod search_model;
mod server_search;
mod signed_mail;
mod snooze;
mod system_search;
mod templates;
mod trackers;
mod translation;
mod types;
mod unmarked_encrypted_mail;

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use rimu_core::{Core, Draft, OutgoingAttachment, DEFAULT_UNDO_WINDOW};
use rimu_embed::{FastEmbedOptions, FastEmbedder};
use rimu_model::Address;
use rimu_store::{
    AccountId, ActionId, DraftAttachment, DraftContent, DraftId, Flags, MailboxId, MailboxRole, OutboxId, OutboxState,
    Scope, ThreadId,
};
use rimu_sync::{
    Credential, CredentialSource, OAuthClient, OAuthCredentials, OAuthProvider, PushEvent, ServerSettings, SmtpServer,
};
use tokio::sync::Notify;

use attached_files::attached_files;
pub use backup::{
    automatic_backups, backup_summary, recover_data_directory, AccountToSignIn, AutomaticBackupInfo, BackupContents,
    BackupCounts, BackupFailure, ImportResult, OmissionReason, OmittedFile, OpenError, RecoveryResult, UnknownAccounts,
};
pub use batches::{BatchAction, BatchInfo, BatchProgress, BatchUndoResult};
pub use copied_markdown::{CopiedMarkdown, MarkdownMessage, MarkdownScope, MarkdownTranslation};
pub use deletions::{DeletionPartInfo, DeletionPlanInfo, ListedConversation, ListedMessage};
pub use encrypted_mail::{EncryptionKind, EncryptionStatus, NewPgpKey, OwnSmimeCertificate, PgpImport, PgpKeyInfo};
pub use error::{MailboxNameProblem, RimuError};
pub use folders::{FolderToDelete, MailboxDeleteSummary, MailboxDeletion, RenamedMailbox};
pub use invite::{InviteAnswer, InviteCard, InviteReply, InviteState, InviteTime, StoredInviteAnswer};
pub use logos::{sender_logo_domain, SenderLogo, SenderLogoSource, SenderLogoState};
pub use lost_undos::{LostUndoAction, LostUndoInfo};
pub use message_source::HeaderLine;
pub use open_items::{open_list_items, OpenListItem};
pub use outgoing_encryption::{
    own_key_problem_text, recipient_key_problem_text, EncryptionCheck, RecipientCheck, RecipientKeyProblem,
    RecipientKeyState,
};
pub use outgoing_signing::OutgoingSigning;
pub use recipient_name::RecipientNameInfo;
pub use rules::{
    rule_field_tests, RuleActionInfo, RuleActionKind, RuleConditionInfo, RuleDraftInfo, RuleError, RuleField, RuleInfo,
    RuleMatchMode, RuleProblem, RuleRun, RuleSkipReason, RuleTest,
};
pub use saved_searches::SavedSearchInfo;
pub use scans::{RecognizedText, ScanProgress, ScannedFile, ScannedFileKind, TextRecognizer};
pub use server_search::{FoundServers, ServersSource};
pub use signed_mail::{PgpKeyOrigin, SenderKeyImport, SigningStatus, SigningUnchecked};
pub use system_search::SystemSearchMessage;
pub use templates::{SaveTemplateResult, TemplateFileInfo, TemplateInfo};
pub use trackers::{
    clean_link, BlockedTracker, CleanedLink, TrackerListFailure, TrackerListInfo, TrackerListRefresh, TrackerListSource,
};
pub use translation::{
    InstalledTranslationModel, TranslatedBody, TranslationDownload, TranslationDownloadListener, TranslationNeed,
};
pub use types::{
    AccountInfo, AssumedFlags, AttachmentFile, AttachmentInfo, AuthMethod, ContactDetails, CoreEvent, DeliverySummary,
    DraftEntry, DraftFile, DraftInfo, EmbedProgress, ImapSecurity, InlineImage, ListFilter, MailboxInfo, MailboxKind,
    MessageCounts, MessageDetailsInfo, MessageLayout, MessageRow, OriginalFile, OutboxEntry, OutboxStatus,
    OutgoingMessage, Person, QuotedDocument, QuotedKind, RemovedAccount, RenderedBody, SearchCorrection, SearchResults,
    SearchSort, SenderAddressInfo, SenderTrust, ServerInfo, SignatureChoices, SignaturePosition, SmartMailbox,
    SmartMailboxInfo, SnippetPart, StorageStats, SyncSummary, TakenBack, UndeliveredMessage, UnsentMessage,
};

uniffi::setup_scaffolding!();

/// Directory of downloaded embedding models inside the data directory.
const MODELS_DIR: &str = "models";
/// The directories under the data directory that hold mail and its indexes.
const MAIL_DIRS: [&str; 3] = ["store", "index", "vectors"];
/// Messages indexed per batch.
const INDEX_BATCH: usize = 500;

/// The smart mailboxes in sidebar order.
const SMART_MAILBOXES: [SmartMailbox; 8] = [
    SmartMailbox::AllInboxes,
    SmartMailbox::Starred,
    SmartMailbox::Snoozed,
    SmartMailbox::Drafts,
    SmartMailbox::Sent,
    SmartMailbox::Archive,
    SmartMailbox::Spam,
    SmartMailbox::Trash,
];

/// How the app runs the embedding model: one text at a time on the calling
/// thread, with no thread pool of its own.
///
/// Background embedding then uses at most one core at the priority of the
/// thread that asked (the app calls from a low-priority one), and a search
/// waits for one message at most before its query is embedded. On an M1 Max
/// this embeds about 20 messages a second; all cores would do about 120 but
/// keep every core busy for the whole first pass.
fn embedding_options() -> FastEmbedOptions {
    FastEmbedOptions { batch_size: 1, threads: Some(1), ..FastEmbedOptions::default() }
}

/// What a smart mailbox gathers.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SmartSource {
    /// The mail in every mailbox with one of these roles.
    Roles(&'static [MailboxRole]),
    /// Starred mail outside Trash and Spam.
    Starred,
    /// The snoozed conversations.
    Snoozed,
}

/// What a smart mailbox gathers.
///
/// Input: the smart mailbox. Returns its roles, or that it is Starred
/// (defined by a flag) or Snoozed (defined by the snoozes).
fn smart_source(kind: SmartMailbox) -> SmartSource {
    match kind {
        SmartMailbox::AllInboxes => SmartSource::Roles(&[MailboxRole::Inbox]),
        SmartMailbox::Starred => SmartSource::Starred,
        SmartMailbox::Snoozed => SmartSource::Snoozed,
        SmartMailbox::Drafts => SmartSource::Roles(&[MailboxRole::Drafts]),
        SmartMailbox::Sent => SmartSource::Roles(&[MailboxRole::Sent]),
        SmartMailbox::Archive => SmartSource::Roles(&[MailboxRole::Archive, MailboxRole::All]),
        SmartMailbox::Spam => SmartSource::Roles(&[MailboxRole::Junk]),
        SmartMailbox::Trash => SmartSource::Roles(&[MailboxRole::Trash]),
    }
}

/// The current time as Unix seconds (zero if the clock is before 1970).
pub(crate) fn unix_now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64)
}

/// The error for Google sign-in without a configured client.
fn not_configured() -> RimuError {
    RimuError::Invalid { message: "Sign in with Google is not set up in this build of Rimu.".to_string() }
}

/// The error for Microsoft sign-in without a configured client.
fn microsoft_not_configured() -> RimuError {
    RimuError::Invalid { message: "Sign in with Microsoft is not set up in this build of Rimu.".to_string() }
}

/// Opens a URL in the user's default browser. Called on a background thread.
#[uniffi::export(callback_interface)]
pub trait UrlOpener: Send + Sync {
    /// Open `url` in the default browser.
    fn open_url(&self, url: String);
}

/// Receives background changes from the core. Called on a background thread.
#[uniffi::export(callback_interface)]
pub trait CoreObserver: Send + Sync {
    /// Something changed; see [`CoreEvent`].
    fn on_event(&self, event: CoreEvent);
}

/// Cut a text the app draws into matched and unmatched pieces.
///
/// Inputs: the text as shown (a subject, a sender name, a preview, a file
/// name) and the matching list of the search's `SearchHighlight`. A word is
/// matched whole, whatever its case or accents. Returns the pieces in order,
/// the text unchanged when joined; empty when nothing matches, so the caller
/// draws the plain text.
#[uniffi::export]
pub fn highlight_text(text: String, terms: Vec<String>) -> Vec<SnippetPart> {
    rimu_core::mark_text(&text, &terms).into_iter().map(|f| SnippetPart { text: f.text, highlighted: f.hl }).collect()
}

/// Guess the servers for an e-mail address, for the user to confirm.
///
/// Known providers (Gmail, Fastmail, iCloud, Outlook, Yahoo, Yandex, Mail.ru)
/// get their published hosts; other domains get `imap.<domain>` and
/// `smtp.<domain>`.
#[uniffi::export]
pub fn guess_servers(email: String) -> ServerInfo {
    server_info(rimu_sync::guess_servers(&email))
}

/// The servers of an account that signs in with Google: Gmail's hosts,
/// whatever the address's domain (Google Workspace accounts included).
#[uniffi::export]
pub fn google_servers() -> ServerInfo {
    server_info(rimu_sync::google_servers())
}

/// The servers of an account that signs in with Microsoft: Outlook's hosts
/// (`outlook.office365.com:993`, `smtp-mail.outlook.com:587` with STARTTLS),
/// whatever the address's domain (Microsoft 365 accounts included).
#[uniffi::export]
pub fn microsoft_servers() -> ServerInfo {
    server_info(rimu_sync::microsoft_servers())
}

/// Convert server settings for the bridge.
fn server_info(settings: rimu_sync::ServerSettings) -> ServerInfo {
    ServerInfo {
        imap_host: settings.imap.host,
        imap_port: settings.imap.port,
        smtp_host: settings.smtp.host,
        smtp_port: settings.smtp.port,
        imap_security: Some(settings.imap.security.into()),
    }
}

/// How a running live-update task is told what to do.
#[derive(Clone)]
struct PushSignals {
    /// Ends the task.
    stop: Arc<Notify>,
    /// Makes it check for mail now: reconnect at once, or sync the inbox again.
    refresh: Arc<Notify>,
}

/// The events a live sync of an inbox is announced with.
///
/// Inputs: the account, the sync's report and what its rules did (see
/// [`rules::rule_runs_for`]). Returns [`CoreEvent::MailChanged`] when mail
/// was stored, linked, changed or removed, when another client's work on a
/// draft changed the local drafts, or when a rule changed a message
/// (lists must be read again either way), then [`CoreEvent::RulesRan`] when
/// a rule matched; nothing for a sync that found and did nothing.
fn synced_events(account_id: i64, report: &rimu_sync::SyncReport, rules: Vec<RuleRun>) -> Vec<CoreEvent> {
    let stored = report.downloaded + report.linked + report.kept;
    let changed = stored + report.flag_changes + report.removed_copies + report.drafts_settled;
    let mut events = Vec::new();
    if changed > 0 || report.rules.applied() > 0 {
        events.push(CoreEvent::MailChanged { account_id, new_messages: report.new_messages as u32 });
    }
    if !rules.is_empty() {
        events.push(CoreEvent::RulesRan { account_id, rules });
    }
    events
}

/// Lock a mutex, recovering the data if another thread panicked while holding it.
fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Result alias for bridge methods.
type Result<T> = std::result::Result<T, RimuError>;

/// The Rimu core, as the app sees it.
#[derive(uniffi::Object)]
pub struct Rimu {
    /// The core, shared with the live-update tasks.
    core: Arc<Core>,
    /// Who to tell about background changes.
    observer: Arc<Mutex<Option<Arc<dyn CoreObserver>>>>,
    /// Signals of the running live-update tasks, by account id.
    pushes: Mutex<HashMap<i64, PushSignals>>,
    /// Each account's running sync rounds, delivery passes and live
    /// connection, which removing the account stops and waits for.
    work: Arc<account_work::AccountWork>,
    /// The saved drafts opened while an account is being removed.
    opened: left_drafts::OpenedDrafts,
    /// Whether stored mail is still being put into the search index.
    refill: Arc<index_refill::IndexRefill>,
    /// Access-token sources for accounts that sign in with Google or
    /// Microsoft, by refresh token (memory only).
    oauth_sources: oauth_sources::OAuthSources,
    /// The data directory, for diagnostics.
    data_dir: PathBuf,
    /// Runtime that drives network work during [`Rimu::sync`].
    runtime: tokio::runtime::Runtime,
    /// Sender logo lookups and their cache policy.
    logos: logos::SenderLogos,
    /// Checks of the downloaded tracker list.
    trackers: trackers::TrackerRefresher,
    /// Held while the search model downloads, so only one download runs.
    model_download: Mutex<()>,
    /// Set to stop the running search model download.
    model_download_stop: std::sync::atomic::AtomicBool,
    /// Translation: the model catalog, the engine and what it translated.
    translation: translation::TranslationState,
}

impl Rimu {
    /// Open the core and start its background work.
    ///
    /// Inputs: as [`Rimu::open`]. Returns the core or the core's error.
    fn open_core(dir: &Path, semantic: bool) -> rimu_core::Result<Arc<Self>> {
        let core = if semantic {
            // The model is loaded when text is first embedded: by a search
            // once the mailbox has vectors, or by background embedding.
            let embedder = FastEmbedder::lazy(&dir.join(MODELS_DIR), embedding_options());
            let core = Core::open_with_embedder(dir, Box::new(embedder))?;
            core.set_semantic_active(rimu_embed::E5_SMALL.is_verified(&search_model::models_dir(dir)));
            core
        } else {
            Core::open(dir)?
        };
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .map_err(|source| rimu_store::StoreError::Io { path: "the network runtime".into(), source })?;
        let core = Arc::new(core);
        recount_in_background(Arc::clone(&core));
        compress_in_background(Arc::clone(&core));
        garbled_text::repair_in_background(Arc::clone(&core));
        address_counts::count_in_background(Arc::clone(&core));
        unmarked_encrypted_mail::find_in_background(Arc::clone(&core));
        backup::back_up_in_background(&core, dir.to_path_buf());
        let refill = index_refill::IndexRefill::start(Arc::clone(&core));
        Ok(Arc::new(Self {
            core,
            observer: Arc::new(Mutex::new(None)),
            pushes: Mutex::new(HashMap::new()),
            work: Arc::new(account_work::AccountWork::default()),
            opened: left_drafts::OpenedDrafts::default(),
            refill,
            oauth_sources: oauth_sources::OAuthSources::default(),
            data_dir: dir.to_path_buf(),
            runtime,
            logos: logos::sender_logos(),
            trackers: trackers::tracker_refresher(),
            model_download: Mutex::new(()),
            model_download_stop: std::sync::atomic::AtomicBool::new(false),
            translation: translation::TranslationState::new(dir),
        }))
    }
}

#[uniffi::export]
impl Rimu {
    /// Open the core in a data directory, creating it as needed.
    ///
    /// Inputs: the directory and whether the core should be able to search
    /// by meaning. With `semantic` the vector store is opened and search by
    /// meaning starts switched on only when the embedding model is already
    /// on disk and verified (a model not yet verified is checked later, off
    /// the main thread, by [`Rimu::search_model_ready`]); the model is loaded
    /// from those checked files when text is first embedded and never
    /// downloaded here (see [`Rimu::download_search_model`] and
    /// [`Rimu::set_search_by_meaning`]). Without it, search by meaning
    /// cannot be switched on later. Returns the core or a storage error.
    #[uniffi::constructor]
    pub fn open(data_dir: String, semantic: bool) -> Result<Arc<Self>> {
        Ok(Self::open_core(Path::new(&data_dir), semantic)?)
    }

    /// As [`Rimu::open`], with an error that says what can be done about it.
    ///
    /// Inputs: as [`Rimu::open`]. For [`OpenError::Damaged`], and only for
    /// that, there is [`recover_data_directory`]. Returns the core or why it
    /// cannot be opened.
    #[uniffi::constructor]
    pub fn open_checked(data_dir: String, semantic: bool) -> std::result::Result<Arc<Self>, OpenError> {
        Ok(Self::open_core(Path::new(&data_dir), semantic)?)
    }

    /// The data directory this core was opened with.
    pub fn data_dir(&self) -> String {
        self.data_dir.to_string_lossy().into_owned()
    }

    /// Add an account, or update the name and servers of an existing one.
    ///
    /// Inputs: the e-mail address, the user name to sign in with (empty or
    /// equal to the address when the address is the user name), the display
    /// name, the servers and how the account signs in. No secret is stored here:
    /// the app keeps the password or refresh token in the Keychain. Returns
    /// the account id.
    pub fn add_account(
        &self,
        email: String,
        username: String,
        display_name: String,
        servers: ServerInfo,
        auth: AuthMethod,
    ) -> Result<i64> {
        let store = self.core.store();
        let id = store.add_account(email.trim(), display_name.trim())?;
        store.set_username(id, Some(&username))?;
        store.set_account_auth(id, auth.into())?;
        let imap = servers.imap_server();
        store.set_secured_imap_server(id, &imap.host, imap.port, imap.security)?;
        store.set_smtp_server(id, servers.smtp_host.trim(), servers.smtp_port)?;
        Ok(id.0)
    }

    /// Check that servers accept a user name and its secret (a password, or
    /// a refresh token from [`Rimu::sign_in_with_google`] or
    /// [`Rimu::sign_in_with_microsoft`]), without storing anything.
    ///
    /// Logs in to IMAP and SMTP and out again. Returns a `Login` error for
    /// refused credentials and a `Network` error when a server cannot be reached.
    pub fn check_login(&self, servers: ServerInfo, username: String, secret: String, auth: AuthMethod) -> Result<()> {
        let settings = ServerSettings {
            imap: servers.imap_server(),
            smtp: SmtpServer { host: servers.smtp_host.trim().to_string(), port: servers.smtp_port },
        };
        // For Google and Microsoft the secret is a refresh token: trade it for an access token first.
        let credential = self.credential_source(auth, secret)?.credential()?;
        Ok(self.runtime.block_on(rimu_sync::check_login(&settings, username.trim(), &credential))?)
    }

    /// Whether "Sign in with Google" can be offered: a Google OAuth client is configured.
    pub fn google_sign_in_available(&self) -> bool {
        self.google_client().is_some()
    }

    /// Whether an address's domain gets its mail through Google (its MX
    /// records point at Google), so the account needs Gmail's servers and an
    /// app password.
    ///
    /// `gmail.com` and `googlemail.com` are true without a lookup. Any
    /// failure (no network, no records, a malformed address) and a lookup
    /// that takes longer than 3 seconds are false. Blocks for up to 3
    /// seconds: call it off the main thread.
    pub fn mail_hosted_by_google(&self, email: String) -> bool {
        self.runtime.block_on(rimu_sync::mail_hosted_by_google(&email))
    }

    /// Whether an address's domain gets its mail through Microsoft
    /// (Outlook.com or Microsoft 365: its MX records point at
    /// `outlook.com`), so the account signs in with Microsoft
    /// ([`Rimu::sign_in_with_microsoft`]), not with a password.
    ///
    /// `outlook.com`, `hotmail.com`, `live.com` and `msn.com` are true
    /// without a lookup. Any failure (no network, no records, a malformed
    /// address) and a lookup that takes longer than 3 seconds are false.
    /// Blocks for up to 3 seconds: call it off the main thread.
    pub fn mail_hosted_by_microsoft(&self, email: String) -> bool {
        self.runtime.block_on(rimu_sync::mail_hosted_by_microsoft(&email))
    }

    /// Sign in with Google in the user's browser.
    ///
    /// Inputs: the address to pre-fill on Google's page and an object that
    /// opens a URL in the default browser. Blocks until the user finishes
    /// (up to five minutes). The user types their password only on Google's
    /// page; Rimu receives a refresh token, which the app must store in the
    /// Keychain and pass as the secret to [`Rimu::check_login`],
    /// [`Rimu::sync`] and [`Rimu::start_push`]. Returns an `Invalid` error
    /// when no Google client is configured and a `Login` error when the user
    /// cancels or Google refuses.
    pub fn sign_in_with_google(&self, login_hint: String, opener: Box<dyn UrlOpener>) -> Result<String> {
        let client = self.google_client().ok_or_else(not_configured)?;
        let provider = OAuthProvider::google();
        let tokens = self.runtime.block_on(rimu_sync::sign_in(&provider, &client, login_hint.trim(), |url| {
            opener.open_url(url.to_string())
        }))?;
        Ok(tokens.refresh_token)
    }

    /// Whether "Sign in with Microsoft" can be offered: a Microsoft OAuth
    /// client id is configured (see [`OAuthClient::microsoft`]).
    pub fn microsoft_sign_in_available(&self) -> bool {
        self.microsoft_client().is_some()
    }

    /// Sign in with Microsoft (Outlook.com or Microsoft 365) in the user's
    /// browser.
    ///
    /// Inputs: the address to pre-fill on Microsoft's page and an object
    /// that opens a URL in the default browser. Blocks until the user
    /// finishes (up to five minutes). The user types their password only on
    /// Microsoft's page; Rimu receives a refresh token, which the app must
    /// store in the Keychain and pass as the secret to
    /// [`Rimu::check_login`], [`Rimu::sync`] and [`Rimu::start_push`].
    /// Microsoft replaces the refresh token as it is used: see
    /// [`Rimu::rotated_secret`]. Returns an `Invalid` error when no
    /// Microsoft client id is configured and a `Login` error when the user
    /// cancels or Microsoft refuses.
    pub fn sign_in_with_microsoft(&self, login_hint: String, opener: Box<dyn UrlOpener>) -> Result<String> {
        let client = self.microsoft_client().ok_or_else(microsoft_not_configured)?;
        let provider = OAuthProvider::microsoft();
        let tokens = self.runtime.block_on(rimu_sync::sign_in(&provider, &client, login_hint.trim(), |url| {
            opener.open_url(url.to_string())
        }))?;
        Ok(tokens.refresh_token)
    }

    /// The refresh token that replaced the one the app holds, if any.
    ///
    /// A provider may hand out a new refresh token whenever an access token
    /// is fetched (Microsoft does; the older one stops working after a
    /// while). Input: the secret the app passed to [`Rimu::check_login`],
    /// [`Rimu::sync`], [`Rimu::deliver`] or [`Rimu::start_push`]. Returns
    /// the newer refresh token for the app to store in the Keychain in its
    /// place, or `None` when the app's secret is current (always for a
    /// password). Never blocks on the network.
    pub fn rotated_secret(&self, secret: String) -> Option<String> {
        self.oauth_sources.newest(&secret)
    }

    /// Set or clear who is told about background changes.
    pub fn set_observer(&self, observer: Option<Box<dyn CoreObserver>>) {
        *lock(&self.observer) = observer.map(Arc::from);
    }

    /// Keep an account's inbox live: new mail arrives within seconds (IMAP
    /// IDLE) and is announced to the observer as [`CoreEvent::MailChanged`];
    /// what the account's rules did with it follows as
    /// [`CoreEvent::RulesRan`]. The rules' actions are only queued here:
    /// the app calls [`Rimu::deliver`] to send them to the server.
    ///
    /// Inputs: the account and its password. Returns at once; the connection
    /// runs in the background and reconnects by itself. Starting it again for
    /// the same account replaces the running one. While the account is being
    /// removed ([`Rimu::remove_account`]) this fails with `NotFound`, and a
    /// running connection ends then.
    pub fn start_push(&self, account_id: i64, secret: String) -> Result<()> {
        let running = self.work.begin(account_id)?;
        let account = self.core.store().account(AccountId(account_id))?;
        let credentials = self.credential_source(account.auth.into(), secret)?;
        let signals = PushSignals { stop: Arc::new(Notify::new()), refresh: Arc::new(Notify::new()) };
        if let Some(previous) = lock(&self.pushes).insert(account_id, signals.clone()) {
            previous.stop.notify_one();
        }
        let (core, observer, removals) = (self.core.clone(), self.observer.clone(), Arc::clone(&self.work));
        let refill = Arc::clone(&self.refill);
        let on_event = move |event: PushEvent| {
            let events = match event {
                PushEvent::Connecting => vec![CoreEvent::PushConnecting { account_id }],
                PushEvent::Connected => vec![CoreEvent::PushConnected { account_id }],
                PushEvent::Synced(report) => {
                    let rules = rules::rule_runs_for(&core, AccountId(account_id), &report.rules);
                    let events = synced_events(account_id, &report, rules);
                    let mail_changed = events.iter().any(|event| match event {
                        CoreEvent::MailChanged { .. } => true,
                        CoreEvent::SyncProgress { .. }
                        | CoreEvent::PushConnecting { .. }
                        | CoreEvent::PushConnected { .. }
                        | CoreEvent::PushDisconnected { .. }
                        | CoreEvent::PushLoginFailed { .. }
                        | CoreEvent::RulesRan { .. } => false,
                    });
                    if mail_changed {
                        // Make the new mail searchable before announcing it
                        // (a removal of the account waits for this: it stops).
                        // Mail that could not be indexed is announced all the same.
                        let removing = || removals.is_removing(account_id);
                        let _ = tokio::task::block_in_place(|| refill.index_waiting(&core, INDEX_BATCH, &removing));
                    }
                    events
                }
                PushEvent::Disconnected { error, retry_in } => {
                    vec![CoreEvent::PushDisconnected { account_id, error, retry_in }]
                }
                PushEvent::LoginFailed(error) => vec![CoreEvent::PushLoginFailed { account_id, error }],
            };
            let target = lock(&observer).clone();
            if let Some(target) = target {
                for event in events {
                    target.on_event(event);
                }
            }
        };
        let push =
            rimu_sync::push_inbox(self.core.clone(), account, credentials, on_event, signals.refresh, signals.stop);
        let work = Arc::clone(&self.work);
        self.runtime.spawn(async move {
            // Counted until it ends, so a removal waits for it.
            let _running = running;
            work.unless_removed(account_id, push).await;
        });
        Ok(())
    }

    /// Stop the live connection of an account, if one is running.
    pub fn stop_push(&self, account_id: i64) {
        if let Some(signals) = lock(&self.pushes).remove(&account_id) {
            signals.stop.notify_one();
        }
    }

    /// Make an account's live connection check for mail now ("Receive Mail").
    ///
    /// Input: the account. A connection waiting to reconnect tries at once
    /// (and its waits start over at 5 seconds); a live one syncs the inbox
    /// again without waiting for the server. Returns at once; the outcome
    /// arrives as the usual events. Returns `false` when no live connection
    /// runs for the account (never started, stopped, or ended by a refused
    /// sign-in).
    pub fn refresh_push(&self, account_id: i64) -> bool {
        match lock(&self.pushes).get(&account_id) {
            Some(signals) => {
                signals.refresh.notify_one();
                true
            }
            None => false,
        }
    }

    /// All accounts, in creation order.
    pub fn accounts(&self) -> Result<Vec<AccountInfo>> {
        let store = self.core.store();
        let mut accounts = Vec::new();
        for account in store.accounts()? {
            let addresses = store.sender_addresses(account.id)?.into_iter().map(SenderAddressInfo::from).collect();
            accounts.push(AccountInfo { addresses, ..AccountInfo::from(account) });
        }
        Ok(accounts)
    }

    /// Change the name the app shows for an account.
    ///
    /// Inputs: the account and its label, trimmed before it is saved (empty
    /// for none: the app then shows the display name, else the address).
    /// The name on sent mail is not changed.
    pub fn set_account_label(&self, account_id: i64, label: String) -> Result<()> {
        Ok(self.core.store().set_label(AccountId(account_id), label.trim())?)
    }

    /// Change an account's display name and signature.
    ///
    /// Inputs: the account, the name written on sent mail, and the signature
    /// in Markdown (either may be empty).
    pub fn update_account(&self, account_id: i64, display_name: String, signature: String) -> Result<()> {
        let store = self.core.store();
        store.set_display_name(AccountId(account_id), display_name.trim())?;
        store.set_signature(AccountId(account_id), &signature)?;
        Ok(())
    }

    /// Choose which mail gets an account's signature and where it goes.
    ///
    /// Inputs: the account and its choices (a switch each for new mail,
    /// replies and forwards, and the place in a reply or forward).
    pub fn set_signature_options(&self, account_id: i64, options: SignatureChoices) -> Result<()> {
        self.core.store().set_signature_options(AccountId(account_id), &options.into())?;
        Ok(())
    }

    /// Remove an account from this device.
    ///
    /// Inputs: the account, the saved drafts that stay (those the user has
    /// open) and those the user chose to delete. First stops the account's work and waits for it
    /// to end: its live connection, and any sync round or delivery pass
    /// running for it, which end at their next network wait and return a
    /// `NotFound` error, but not before the message being handed to the
    /// server is through (10 seconds at most; no other follows it). Until the
    /// removal is over, new ones (and
    /// [`Rimu::start_push`]) fail the same way. Then deletes its local mail,
    /// drafts and queued work; nothing changes on the server. Of its saved
    /// drafts those named to stay are kept without an account
    /// ([`Rimu::left_drafts`]), and so is one that was made, or saved again,
    /// after this was called, or opened since then ([`Rimu::load_draft`]),
    /// unless it is named to be deleted. Blocks until
    /// done: call it off the main thread. Asked for twice at once, the second
    /// call finds the account gone and fails with `NotFound`. The caller
    /// removes the account's secret from the Keychain. Returns how many
    /// messages were deleted locally, and what waited to go out: a message
    /// that was not handed to the server comes back as a draft without an
    /// account, stored in the step that deletes the account.
    pub fn remove_account(
        &self,
        account_id: i64,
        kept_drafts: Vec<i64>,
        deleted_drafts: Vec<i64>,
    ) -> Result<RemovedAccount> {
        // Before anything is waited for: what is written or opened meanwhile stays.
        let noting = self.opened.note_from_now();
        let ids = |drafts: Vec<i64>| drafts.into_iter().map(DraftId).collect::<Vec<_>>();
        let (kept, deleted) = (ids(kept_drafts), ids(deleted_drafts));
        let mut going = self.core.store().drafts_going_with(AccountId(account_id), &kept, &deleted)?;
        let _stop = self.core.stop_sending(AccountId(account_id));
        let _removal = self.work.quiesce(account_id);
        self.stop_push(account_id);
        // Held to the end: a draft is opened before the account goes, and stays, or is gone.
        let opened = noting.opened();
        going.keep_opened(|draft| opened.has(draft));
        let removed = self.core.remove_account_keeping(AccountId(account_id), Some(&going))?;
        drop(opened);
        Ok(RemovedAccount {
            messages: removed.messages as u64,
            drafts: removed.drafts.into_iter().map(|draft| draft.0).collect(),
            unsent: removed
                .unsent
                .into_iter()
                .map(|message| UnsentMessage {
                    outbox_id: message.outbox.0,
                    draft_id: message.draft.0,
                    draft: self.stored_answering_info(message.content, None),
                })
                .collect(),
            undelivered: removed
                .undelivered
                .into_iter()
                .map(|m| UndeliveredMessage { outbox_id: m.id.0, subject: m.subject, error: m.error })
                .collect(),
        })
    }

    /// The servers configured for an account, for display (for example in
    /// an error that names the host).
    ///
    /// Input: the account. Returns `None` when it has no IMAP server
    /// configured; a missing SMTP server falls back to the IMAP host.
    pub fn account_servers(&self, account_id: i64) -> Result<Option<ServerInfo>> {
        let account = self.core.store().account(AccountId(account_id))?;
        let imap_security = Some(account.imap_security.into());
        Ok(account.imap.map(|(imap_host, imap_port)| {
            let (smtp_host, smtp_port) = account.smtp.unwrap_or_else(|| (imap_host.clone(), 465));
            ServerInfo { imap_host, imap_port, smtp_host, smtp_port, imap_security }
        }))
    }

    /// Add an address (alias) the account can send from, or change the
    /// display name of one it already has.
    ///
    /// Inputs: the account, the address and the name shown to recipients.
    /// Mail that came from it so far is counted as sent from then on, in the
    /// background. Returns false when the address is the account's own.
    pub fn add_sender_address(&self, account_id: i64, email: String, display_name: String) -> Result<bool> {
        let added = self.core.store().add_sender_address(AccountId(account_id), &email, &display_name)?;
        address_counts::count_in_background(Arc::clone(&self.core));
        Ok(added)
    }

    /// Remove an alias. The account's own address cannot be removed; if the
    /// alias was the default, the account's own address becomes the default.
    ///
    /// Inputs: the account and the address. Returns the alias as it was
    /// stored, for [`Rimu::restore_sender_address`], or `None` when there was none.
    pub fn remove_sender_address(&self, account_id: i64, email: String) -> Result<Option<SenderAddressInfo>> {
        Ok(self.core.store().remove_sender_address(AccountId(account_id), &email)?.map(SenderAddressInfo::from))
    }

    /// Bring a removed alias back as it was, all of it or nothing. If it was
    /// the default it is that again, unless another alias was made the default since.
    ///
    /// Inputs: the account and what [`Rimu::remove_sender_address`]
    /// returned. An address the account has again already stays as it is.
    /// Returns a not-found error for an unknown account.
    pub fn restore_sender_address(&self, account_id: i64, removed: SenderAddressInfo) -> Result<()> {
        self.core.store().restore_sender_address(AccountId(account_id), &removed.into())?;
        address_counts::count_in_background(Arc::clone(&self.core));
        Ok(())
    }

    /// Choose the address new mail of an account is sent from.
    ///
    /// Inputs: the account and one of its sender addresses.
    pub fn set_default_sender(&self, account_id: i64, email: String) -> Result<()> {
        Ok(self.core.store().set_default_sender(AccountId(account_id), &email)?)
    }

    /// The mailboxes of an account with their counts, by name.
    pub fn mailboxes(&self, account_id: i64) -> Result<Vec<MailboxInfo>> {
        let store = self.core.store();
        let mut out = Vec::new();
        for mailbox in store.mailboxes(AccountId(account_id))? {
            let (total, unread) = store.mailbox_counts(mailbox.id)?;
            out.push(MailboxInfo::new(mailbox, total, unread));
        }
        Ok(out)
    }

    /// The smart mailboxes with their counts, in sidebar order.
    ///
    /// All inboxes leaves out snoozed conversations; Snoozed counts
    /// conversations (total, and those with unread Inbox mail), every other
    /// one messages.
    pub fn smart_mailboxes(&self) -> Result<Vec<SmartMailboxInfo>> {
        let store = self.core.store();
        let mut out = Vec::new();
        for kind in SMART_MAILBOXES {
            let (total, unread) = match smart_source(kind) {
                SmartSource::Roles(roles) => store.role_counts(roles)?,
                SmartSource::Starred => store.flagged_counts(Flags::FLAGGED)?,
                SmartSource::Snoozed => store.snoozed_counts()?,
            };
            out.push(SmartMailboxInfo { kind, total, unread });
        }
        Ok(out)
    }

    /// One window of a smart mailbox's messages, newest first.
    ///
    /// Inputs: the smart mailbox, the number of rows to skip and the number
    /// to return. Each row names the real mailbox to act on. Snoozed, which
    /// is made of conversations, gives its conversation rows (as
    /// [`Rimu::smart_conversations`]).
    pub fn smart_messages(&self, kind: SmartMailbox, offset: u32, limit: u32) -> Result<Vec<MessageRow>> {
        let store = self.core.store();
        let rows = match smart_source(kind) {
            SmartSource::Roles(roles) => store.list_roles(roles, offset as usize, limit as usize)?,
            SmartSource::Starred => store.list_flagged(Flags::FLAGGED, offset as usize, limit as usize)?,
            SmartSource::Snoozed => return self.conversations(Scope::Snoozed, offset, limit),
        };
        Ok(rows
            .into_iter()
            .map(|(row, mailbox)| MessageRow { mailbox_id: Some(mailbox.0), ..MessageRow::from(row) })
            .collect())
    }

    /// One window of a mailbox's conversations, newest first: one row per
    /// thread, showing its newest message and how many messages it stands for.
    ///
    /// Inputs: the mailbox, the number of rows to skip and the number to return.
    pub fn mailbox_conversations(&self, mailbox_id: i64, offset: u32, limit: u32) -> Result<Vec<MessageRow>> {
        self.conversations(Scope::Mailbox(MailboxId(mailbox_id)), offset, limit)
    }

    /// One window of the conversations of several mailboxes together, newest
    /// first (a parent label that stands for the labels under it). A thread
    /// with messages in more than one of them is one row.
    ///
    /// Inputs: the mailboxes, the number of rows to skip and the number to return.
    pub fn mailboxes_conversations(&self, mailbox_ids: Vec<i64>, offset: u32, limit: u32) -> Result<Vec<MessageRow>> {
        let ids: Vec<MailboxId> = mailbox_ids.into_iter().map(MailboxId).collect();
        self.conversations(Scope::Mailboxes(&ids), offset, limit)
    }

    /// One window of a smart mailbox's conversations, newest first; All
    /// inboxes puts conversations back from a snooze first and leaves out
    /// snoozed ones, and Snoozed lists those soonest back first.
    ///
    /// Inputs: the smart mailbox, the number of rows to skip and the number to return.
    pub fn smart_conversations(&self, kind: SmartMailbox, offset: u32, limit: u32) -> Result<Vec<MessageRow>> {
        match smart_source(kind) {
            SmartSource::Roles(roles) => self.conversations(Scope::Roles(roles), offset, limit),
            SmartSource::Starred => self.conversations(Scope::Flagged(Flags::FLAGGED), offset, limit),
            SmartSource::Snoozed => self.conversations(Scope::Snoozed, offset, limit),
        }
    }

    /// One window of a mailbox's conversations under quick filters; otherwise
    /// as [`Rimu::mailbox_conversations`].
    ///
    /// Inputs: the mailbox, the filters, the threads listed whether they match
    /// or not (the ones the user opened under these filters), the number of
    /// listed rows to skip and the number to return.
    pub fn mailbox_conversations_filtered(
        &self,
        mailbox_id: i64,
        filter: ListFilter,
        keep_threads: Vec<i64>,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<MessageRow>> {
        self.conversations_filtered(Scope::Mailbox(MailboxId(mailbox_id)), filter, keep_threads, offset, limit)
    }

    /// One window of the conversations of several mailboxes together under
    /// quick filters; otherwise as [`Rimu::mailboxes_conversations`].
    ///
    /// Inputs: the mailboxes, the filters, the threads listed whether they
    /// match or not, the number of listed rows to skip and the number to return.
    pub fn mailboxes_conversations_filtered(
        &self,
        mailbox_ids: Vec<i64>,
        filter: ListFilter,
        keep_threads: Vec<i64>,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<MessageRow>> {
        let ids: Vec<MailboxId> = mailbox_ids.into_iter().map(MailboxId).collect();
        self.conversations_filtered(Scope::Mailboxes(&ids), filter, keep_threads, offset, limit)
    }

    /// One window of a smart mailbox's conversations under quick filters;
    /// otherwise as [`Rimu::smart_conversations`].
    ///
    /// Inputs: the smart mailbox, the filters, the threads listed whether
    /// they match or not, the number of listed rows to skip and the number
    /// to return.
    pub fn smart_conversations_filtered(
        &self,
        kind: SmartMailbox,
        filter: ListFilter,
        keep_threads: Vec<i64>,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<MessageRow>> {
        let scope = match smart_source(kind) {
            SmartSource::Roles(roles) => Scope::Roles(roles),
            SmartSource::Starred => Scope::Flagged(Flags::FLAGGED),
            SmartSource::Snoozed => Scope::Snoozed,
        };
        self.conversations_filtered(scope, filter, keep_threads, offset, limit)
    }

    /// The messages of a conversation, oldest first.
    ///
    /// Inputs: the thread id from a row, that row's message id (the message
    /// the conversation is opened on) and its mailbox (the one it is opened
    /// from), if known. Messages in Trash or Junk only, and drafts, are left
    /// out unless the conversation is opened from the mailbox they are in
    /// (see [`rimu_store::Store::thread_messages`]). Each message names the
    /// mailbox to act on.
    pub fn thread_messages(
        &self,
        thread_id: i64,
        opened_message: Option<u64>,
        opened_from: Option<i64>,
    ) -> Result<Vec<MessageRow>> {
        let mut rows = Vec::new();
        for message in
            self.core.store().thread_messages(ThreadId(thread_id), opened_message, opened_from.map(MailboxId))?
        {
            let mailbox_id = self.core.default_mailbox(message.doc_id)?.map(|m| m.0);
            rows.push(MessageRow { mailbox_id, ..MessageRow::from(message) });
        }
        Ok(rows)
    }

    /// The highest message id stored so far; zero when the store is empty.
    ///
    /// Use it as the "seen up to here" mark for new-mail notifications:
    /// whatever is stored later has a higher id, whatever its date.
    pub fn latest_message_id(&self) -> Result<u64> {
        Ok(self.core.store().latest_message_id()?)
    }

    /// Inbox messages of an account stored after a mark, most recently stored first.
    ///
    /// Inputs: the account, a mark from [`Rimu::latest_message_id`] and the
    /// maximum number of rows. This is exactly the mail that arrived since
    /// the mark was taken, for notifications.
    pub fn inbox_messages_after(&self, account_id: i64, after_message_id: u64, limit: u32) -> Result<Vec<MessageRow>> {
        let rows = self.core.store().inbox_messages_after(AccountId(account_id), after_message_id, limit as usize)?;
        Ok(rows
            .into_iter()
            .map(|(row, mailbox)| MessageRow { mailbox_id: Some(mailbox.0), ..MessageRow::from(row) })
            .collect())
    }

    /// One window of a mailbox's messages, newest first.
    ///
    /// Inputs: the mailbox, the number of rows to skip and the number to return.
    pub fn messages(&self, mailbox_id: i64, offset: u32, limit: u32) -> Result<Vec<MessageRow>> {
        let rows = self.core.store().list_mailbox(MailboxId(mailbox_id), offset as usize, limit as usize)?;
        Ok(rows.into_iter().map(|row| MessageRow { mailbox_id: Some(mailbox_id), ..MessageRow::from(row) }).collect())
    }

    /// Search mail with Rimu's query language.
    ///
    /// Inputs: the query, the number of rows to skip and the number to return.
    pub fn search(&self, query: String, offset: u32, limit: u32) -> Result<SearchResults> {
        self.search_sorted(query, SearchSort::Relevance, 0, offset, limit)
    }

    /// Search with a chosen order.
    ///
    /// Inputs: the query, the order, the user's offset from UTC in seconds
    /// (east positive; it decides what `after:today`, `before:yesterday` and
    /// `after:7d` mean), the number of rows to skip and the number to return.
    /// A date order lists the matches by meaning only when nothing matches
    /// by word.
    pub fn search_sorted(
        &self,
        query: String,
        sort: SearchSort,
        utc_offset_seconds: i32,
        offset: u32,
        limit: u32,
    ) -> Result<SearchResults> {
        let clock = rimu_core::DayClock { now: unix_now(), utc_offset: utc_offset_seconds };
        let page = self.core.search_sorted(&query, sort.into(), clock, limit as usize, offset as usize)?;
        let rows = self.with_places(page.rows.into_iter().map(MessageRow::from).collect())?;
        let corrections =
            page.corrections.into_iter().map(|c| SearchCorrection { typed: c.typed, used: c.used }).collect();
        Ok(SearchResults { total: page.total as u64, rows, corrections, highlight: page.highlight.into() })
    }

    /// Which of some messages a search finds now, without reading its
    /// results. For rows of a long search whose messages were moved.
    ///
    /// Inputs: the query, the order and the offset from UTC as for
    /// [`Rimu::search_sorted`], the message ids, and flags some of them are
    /// taken to have instead of their own, to ask whether the search would
    /// find them if they had not been changed. Returns the rows of
    /// those found, in the order given, as `search_sorted` has them but
    /// without an excerpt and without `meaning_only`.
    pub fn search_among(
        &self,
        query: String,
        sort: SearchSort,
        utc_offset_seconds: i32,
        message_ids: Vec<u64>,
        assumed: Vec<AssumedFlags>,
    ) -> Result<Vec<MessageRow>> {
        let assumed: Vec<_> = assumed.into_iter().map(Into::into).collect();
        let clock = rimu_core::DayClock { now: unix_now(), utc_offset: utc_offset_seconds };
        let found = self.core.search_among(&query, sort.into(), clock, &message_ids, &assumed)?;
        self.with_places(found.into_iter().map(MessageRow::from).collect())
    }

    /// Render a message body as a safe HTML document.
    ///
    /// Inputs: the message and whether the user asked to load its remote
    /// images this once. They also load when the sender is always allowed;
    /// known trackers and tracking pixels never do. Returns the document
    /// and what was found, including the removed trackers' vendors and hosts.
    pub fn render_message(&self, message_id: u64, allow_remote: bool) -> Result<RenderedBody> {
        Ok(self.core.render_message(message_id, allow_remote)?.into())
    }

    /// [`Rimu::render_message`] with the words a search matched marked in
    /// the body.
    ///
    /// Inputs: as [`Rimu::render_message`], plus the words to mark
    /// (`SearchHighlight::body` of the search being browsed; empty marks
    /// nothing). Each matched word is wrapped whole in
    /// `<mark class="rimu-match">`, drawn by the document's base style with
    /// the `--rimu-highlight-match` background. Returns the document and
    /// what was found.
    pub fn render_message_highlighted(
        &self,
        message_id: u64,
        allow_remote: bool,
        terms: Vec<String>,
    ) -> Result<RenderedBody> {
        Ok(self.core.render_message_marked(message_id, allow_remote, &terms)?.into())
    }

    /// [`Rimu::render_message_highlighted`] in a chosen layout.
    ///
    /// Inputs: as [`Rimu::render_message_highlighted`], plus the layout.
    /// With [`MessageLayout::Simplified`] an HTML message is shown without the
    /// sender's layout, styles and hidden text: its text, links, lists,
    /// data tables and pictures in the reader's font and the app's colours
    /// (`needs_light_paper` is then false and `simplified` true). Remote
    /// content, trackers, folded quotes and marked words are as in the mail
    /// as sent. A plain-text message is the same in both layouts
    /// (`is_html` false). Returns the document and what was found.
    pub fn render_message_laid_out(
        &self,
        message_id: u64,
        allow_remote: bool,
        terms: Vec<String>,
        layout: MessageLayout,
    ) -> Result<RenderedBody> {
        Ok(self.core.render_message_laid_out(message_id, allow_remote, &terms, layout.into())?.into())
    }

    /// How many messages are stored and how many still wait for the search
    /// index. Unlike [`Rimu::storage_stats`] it reads no directories, so it
    /// is cheap enough to call every few seconds during a sync. Returns the
    /// counts or a storage error.
    pub fn message_counts(&self) -> Result<MessageCounts> {
        let (messages, unindexed) = self.core.store().message_counts()?;
        Ok(MessageCounts { messages, unindexed })
    }

    /// How much mail is kept on this device: message counts and the size on
    /// disk of the store and the search indexes, without the embedding model
    /// and without the cached sender logos (which share the store's database
    /// file; their image bytes are subtracted). Walks those directories, so
    /// call it off the main thread. Returns the statistics or a storage error.
    pub fn storage_stats(&self) -> Result<StorageStats> {
        let (messages, unindexed) = self.core.store().message_counts()?;
        // The mail itself: the store, the keyword index and the vectors. The
        // downloaded embedding model is not mail and is left out.
        let on_disk: u64 = MAIL_DIRS.iter().map(|name| directory_size(&self.data_dir.join(name))).sum();
        let bytes = on_disk.saturating_sub(self.core.store().sender_logo_bytes()?);
        Ok(StorageStats { messages, unindexed, bytes })
    }

    /// The senders whose remote content always loads, by address.
    pub fn remote_senders(&self) -> Result<Vec<String>> {
        Ok(self.core.store().remote_senders()?)
    }

    /// Always load remote content from a sender, or stop doing so.
    ///
    /// Inputs: the sender's address ([`RenderedBody::sender`]) and whether its
    /// remote content should always load.
    pub fn set_remote_sender(&self, address: String, always: bool) -> Result<()> {
        Ok(self.core.set_remote_sender(&address, always)?)
    }

    /// The blocked senders, ordered by address, each with when it was blocked.
    ///
    /// Returns the list, or a storage error.
    pub fn blocked_senders(&self) -> Result<Vec<types::BlockedSenderInfo>> {
        Ok(self.core.blocked_senders()?.into_iter().map(types::BlockedSenderInfo::from).collect())
    }

    /// Block a sender, or unblock it.
    ///
    /// Inputs: the sender's address (case and surrounding spaces do not
    /// matter; no display name) and whether it should be blocked. New Inbox
    /// mail from a blocked sender is moved to Junk and not announced; mail
    /// already stored stays where it is. Returns a storage error on failure.
    pub fn set_sender_blocked(&self, address: String, blocked: bool) -> Result<()> {
        Ok(self.core.set_sender_blocked(&address, blocked)?)
    }

    /// Whether a sender is blocked.
    ///
    /// Input: the sender's address (case does not matter). Returns the
    /// answer, or a storage error.
    pub fn is_sender_blocked(&self, address: String) -> Result<bool> {
        Ok(self.core.is_sender_blocked(&address)?)
    }

    /// Undo an unblock: block the sender again with its original time.
    ///
    /// Inputs: the address and the `added_at` of the
    /// `BlockedSenderInfo` that was removed. Returns a storage
    /// error on failure.
    pub fn restore_blocked_sender(&self, address: String, added_at: i64) -> Result<()> {
        Ok(self.core.restore_blocked_sender(&address, added_at)?)
    }

    /// What unsubscribing from a message's sender would do.
    ///
    /// Input: the message. Returns the offer (from the message's
    /// `List-Unsubscribe` links: one-click, else a message, else a web
    /// page), or `None` when the message has no usable link, is in Junk,
    /// Sent or Drafts, has more than one sender, or comes from one of the
    /// user's own addresses. Its `sender_verified` says whether the
    /// account's provider confirmed the sender. Errors only when the store
    /// fails.
    pub fn unsubscribe_offer(&self, message_id: u64) -> Result<Option<types::UnsubscribeOffer>> {
        Ok(self.core.unsubscribe_offer(message_id)?.map(types::UnsubscribeOffer::from))
    }

    /// Unsubscribe with a one-click request (blocks for up to 5 seconds;
    /// call it off the main thread).
    ///
    /// Input: the message; the link is read again from it. Sends
    /// `List-Unsubscribe=One-Click` to the link with the guarded HTTPS
    /// client and records the sender only when the server answers `2xx`.
    /// Returns `Ok(())`; [`RimuError::Invalid`] when the message has no
    /// one-click offer or its link is refused; [`RimuError::Network`] when
    /// the request failed or the server answered another status (nothing
    /// is recorded).
    pub fn unsubscribe_one_click(&self, message_id: u64) -> Result<()> {
        Ok(self.core.unsubscribe_one_click(message_id, &rimu_net::UreqOneClick::new())?)
    }

    /// Unsubscribe by e-mail: queue the message the message's `mailto:`
    /// link asks for and record the sender.
    ///
    /// Inputs: the message and the undo-send delay in seconds. The message
    /// goes from the offer's `own_address` to the link's address only.
    /// Returns the outbox id for [`Rimu::cancel_send`]; after cancelling,
    /// clear the mark with [`Rimu::set_unsubscribe_requested`].
    /// [`RimuError::Invalid`] when the message has no e-mail offer.
    pub fn unsubscribe_email(&self, message_id: u64, undo_seconds: u32) -> Result<i64> {
        let id = self.core.unsubscribe_email(message_id, Duration::from_secs(u64::from(undo_seconds)))?;
        Ok(id.0)
    }

    /// Record or forget that the user unsubscribed from a sender.
    ///
    /// Inputs: the sender's address (case and surrounding spaces do not
    /// matter) and whether it is unsubscribed. Returns a storage error on
    /// failure.
    pub fn set_unsubscribe_requested(&self, address: String, requested: bool) -> Result<()> {
        Ok(self.core.set_unsubscribe_requested(&address, requested)?)
    }

    /// The senders the user unsubscribed from, ordered by
    /// address. Returns the list, or a storage error.
    pub fn unsubscribe_requested_senders(&self) -> Result<Vec<String>> {
        Ok(self.core.unsubscribe_requested_senders()?)
    }

    /// Header details of a message: people, attachments, mailbox to act
    /// on, what its OpenPGP or S/MIME signature says, and for encrypted
    /// mail what became of opening it.
    ///
    /// Input: the message. A signature that cannot be looked at (a storage
    /// failure while checking) is reported as none, so the message still
    /// opens. Returns the details.
    pub fn message_details(&self, message_id: u64) -> Result<MessageDetailsInfo> {
        let mut details: MessageDetailsInfo = self.core.message_details(message_id)?.into();
        details.signing = self.core.signing_status(message_id).ok().flatten().map(SigningStatus::from);
        details.encryption = self.core.encryption_status(message_id).ok().flatten().map(EncryptionStatus::from);
        Ok(details)
    }

    /// Fetch one attachment of a message, to open or save it.
    ///
    /// Inputs: the message and the attachment's position in
    /// [`MessageDetailsInfo::attachments`]. Returns `None` when there is no
    /// attachment at that position.
    pub fn attachment(&self, message_id: u64, index: u32) -> Result<Option<AttachmentFile>> {
        Ok(self.core.attachment(message_id, index as usize)?.map(|file| AttachmentFile {
            filename: file.filename,
            mime: file.mime,
            data: file.data,
        }))
    }

    /// Suggest recipients for the text typed in an address field.
    ///
    /// Inputs: the typed text and the maximum number of suggestions. People
    /// written to often and recently come first.
    pub fn suggest_recipients(&self, typed: String, limit: u32) -> Result<Vec<Person>> {
        let suggestions = self.core.suggest_recipients(&typed, limit as usize)?;
        Ok(suggestions.into_iter().map(|s| Person { name: s.name, email: s.email }).collect())
    }

    /// What the mail on this Mac says about an address. Nothing is looked up elsewhere.
    ///
    /// Input: the address. Returns `None` for one no mail came from or went to.
    pub fn contact_details(&self, email: String) -> Result<Option<ContactDetails>> {
        Ok(self.core.contact(&email)?.map(ContactDetails::from))
    }

    /// Prepare a reply: recipients, a `Re:` subject, two empty lines of
    /// Markdown to type in, and the original as the draft's quoted part
    /// ([`DraftInfo::quoted`]): a line saying who wrote it and when, then
    /// the message as it is shown, HTML kept as HTML, which is sent as a
    /// quote. The inline images its HTML shows are attached again. A reply
    /// to encrypted mail has no quoted part and hides a hidden subject
    /// ([`DraftInfo::answers_encrypted`]).
    ///
    /// Inputs: the message and whether to reply to everyone. Returns a draft
    /// to edit and pass to [`Rimu::send`].
    pub fn reply_draft(&self, message_id: u64, reply_all: bool) -> Result<DraftInfo> {
        Ok(self.answering_info(self.core.reply_draft(message_id, reply_all)?))
    }

    /// Prepare a forward of a message: no recipients, a `Fwd:` subject, two
    /// empty lines of Markdown to type in, and the original as the draft's
    /// quoted part ([`DraftInfo::quoted`]): a "Forwarded message" block and
    /// the message as it is shown, HTML kept as HTML. Its regular attachments
    /// and the inline images its HTML shows are attached again. A forward of
    /// encrypted mail starts without all of that
    /// ([`DraftInfo::answers_encrypted`]).
    pub fn forward_draft(&self, message_id: u64) -> Result<DraftInfo> {
        Ok(self.answering_info(self.core.forward_draft(message_id)?))
    }

    /// Render a draft's quoted original as a safe HTML document, to show it
    /// while the draft is written.
    ///
    /// Inputs: the quoted HTML (`QuotedOriginal::html`) and, as
    /// `forward_of`, the message the draft forwards or answers, if known.
    /// Inline images get the `rimu-cid:` scheme; the app serves them from
    /// the draft's inline attachments. Remote content is blocked unless
    /// that message's sender is always allowed; trackers never load. The
    /// header block (a forward's "Forwarded message" lines, a reply's line
    /// saying who wrote the original) is left out of the document, and a
    /// reply's original is shown without its quote. Returns the document,
    /// whether it needs the light paper card in dark appearance, and the
    /// header's kind, sender and date.
    pub fn render_quoted(&self, html: String, forward_of: Option<u64>) -> Result<QuotedDocument> {
        Ok(self.core.render_quoted(&html, forward_of)?.into())
    }

    /// Render a Markdown draft as a safe HTML document for the live preview.
    pub fn preview_markdown(&self, markdown: String) -> String {
        self.core.preview_markdown(&markdown)
    }

    /// Fetch an inline image for a `rimu-cid:` URL.
    ///
    /// Inputs: the message and the content id. Returns `None` if the message
    /// has no such part.
    pub fn inline_image(&self, message_id: u64, content_id: String) -> Result<Option<InlineImage>> {
        Ok(self
            .core
            .inline_image(message_id, &content_id)?
            .map(|part| InlineImage { mime: part.mime, data: part.data }))
    }

    /// Mark a message read or unread.
    ///
    /// Inputs: the mailbox being viewed, the message and the wanted state.
    /// Returns the action id for [`Rimu::undo`], or `None` if nothing changed.
    pub fn set_read(&self, mailbox_id: i64, message_id: u64, read: bool) -> Result<Option<i64>> {
        self.flag(mailbox_id, message_id, Flags::SEEN, read)
    }

    /// Star or unstar a message.
    ///
    /// Inputs and return value as for [`Rimu::set_read`].
    pub fn set_starred(&self, mailbox_id: i64, message_id: u64, starred: bool) -> Result<Option<i64>> {
        self.flag(mailbox_id, message_id, Flags::FLAGGED, starred)
    }

    /// Archive a message. Returns the action id for [`Rimu::undo`].
    pub fn archive(&self, mailbox_id: i64, message_id: u64) -> Result<i64> {
        self.move_to(mailbox_id, message_id, MailboxRole::Archive)
    }

    /// Move a message to Trash. Returns the action id for [`Rimu::undo`].
    pub fn trash(&self, mailbox_id: i64, message_id: u64) -> Result<i64> {
        self.move_to(mailbox_id, message_id, MailboxRole::Trash)
    }

    /// Archive a whole conversation as seen in a mailbox.
    ///
    /// Returns one action id per message moved; undo them with [`Rimu::undo_all`].
    pub fn archive_thread(&self, mailbox_id: i64, thread_id: i64) -> Result<Vec<i64>> {
        self.move_thread(mailbox_id, thread_id, MailboxRole::Archive)
    }

    /// Move a whole conversation as seen in a mailbox to Trash.
    ///
    /// Returns one action id per message moved; undo them with [`Rimu::undo_all`].
    pub fn trash_thread(&self, mailbox_id: i64, thread_id: i64) -> Result<Vec<i64>> {
        self.move_thread(mailbox_id, thread_id, MailboxRole::Trash)
    }

    /// Move a message to the account's Spam folder ("Move to Spam").
    /// Returns the action id for [`Rimu::undo`]; an error when the account
    /// has no Spam folder.
    pub fn spam(&self, mailbox_id: i64, message_id: u64) -> Result<i64> {
        self.move_to(mailbox_id, message_id, MailboxRole::Junk)
    }

    /// Move a message to the account's Inbox ("Not Spam", from the Spam
    /// folder). Returns the action id for [`Rimu::undo`].
    pub fn not_spam(&self, mailbox_id: i64, message_id: u64) -> Result<i64> {
        self.move_to(mailbox_id, message_id, MailboxRole::Inbox)
    }

    /// Move a whole conversation as seen in a mailbox to the account's Spam folder.
    ///
    /// Returns one action id per message moved; undo them with
    /// [`Rimu::undo_all`]. An error when the account has no Spam folder.
    pub fn spam_thread(&self, mailbox_id: i64, thread_id: i64) -> Result<Vec<i64>> {
        self.move_thread(mailbox_id, thread_id, MailboxRole::Junk)
    }

    /// Move a whole conversation as seen in a mailbox (the Spam folder) to
    /// the account's Inbox.
    ///
    /// Returns one action id per message moved; undo them with [`Rimu::undo_all`].
    pub fn not_spam_thread(&self, mailbox_id: i64, thread_id: i64) -> Result<Vec<i64>> {
        self.move_thread(mailbox_id, thread_id, MailboxRole::Inbox)
    }

    /// Move a whole conversation to another mailbox of the same account.
    ///
    /// Inputs: the mailbox being viewed, the thread and the destination
    /// mailbox. Returns the action ids for [`Rimu::undo_all`]; empty when
    /// the conversation is already there.
    pub fn move_thread_to(&self, mailbox_id: i64, thread_id: i64, destination_id: i64) -> Result<Vec<i64>> {
        let actions = self.core.move_thread_to(
            MailboxId(mailbox_id),
            ThreadId(thread_id),
            MailboxId(destination_id),
            DEFAULT_UNDO_WINDOW,
        )?;
        Ok(actions.into_iter().map(|a| a.0).collect())
    }

    /// The labels of a conversation (Gmail): its mailboxes without a special role.
    ///
    /// Input: the thread. A label added a moment ago counts at once. Returns
    /// the mailbox ids.
    pub fn thread_labels(&self, thread_id: i64) -> Result<Vec<i64>> {
        Ok(self.core.thread_labels(ThreadId(thread_id))?.into_iter().map(|m| m.0).collect())
    }

    /// Give a whole conversation another label (Gmail) without moving it.
    ///
    /// Inputs: the mailbox being viewed, the thread and the label's mailbox.
    /// Returns the action ids for [`Rimu::undo_all`]; empty when every
    /// message already has the label.
    pub fn add_thread_label(&self, mailbox_id: i64, thread_id: i64, label_id: i64) -> Result<Vec<i64>> {
        let actions = self.core.add_thread_label(
            MailboxId(mailbox_id),
            ThreadId(thread_id),
            MailboxId(label_id),
            DEFAULT_UNDO_WINDOW,
        )?;
        Ok(actions.into_iter().map(|a| a.0).collect())
    }

    /// Take a label off a whole conversation (Gmail); it keeps its other labels.
    ///
    /// Inputs: the thread and the label's mailbox. Returns the action ids
    /// for [`Rimu::undo_all`].
    pub fn remove_thread_label(&self, thread_id: i64, label_id: i64) -> Result<Vec<i64>> {
        let actions = self.core.remove_thread_label(ThreadId(thread_id), MailboxId(label_id), DEFAULT_UNDO_WINDOW)?;
        Ok(actions.into_iter().map(|a| a.0).collect())
    }

    /// Mark a whole conversation as seen in a mailbox read or unread.
    ///
    /// Returns the ids of the actions that changed something.
    pub fn set_thread_read(&self, mailbox_id: i64, thread_id: i64, read: bool) -> Result<Vec<i64>> {
        let none = Flags::default();
        let (add, remove) = if read { (Flags::SEEN, none) } else { (none, Flags::SEEN) };
        let actions =
            self.core.set_thread_flags(MailboxId(mailbox_id), ThreadId(thread_id), add, remove, DEFAULT_UNDO_WINDOW)?;
        Ok(actions.into_iter().map(|a| a.0).collect())
    }

    /// Undo several actions as one, newest first.
    ///
    /// Input: the action ids as returned. Those that can no longer be undone
    /// are passed over. Returns true only if every one of them could still
    /// be undone, or an error with nothing undone: calling it again then
    /// undoes them all.
    pub fn undo_all(&self, action_ids: Vec<i64>) -> Result<bool> {
        let actions: Vec<ActionId> = action_ids.into_iter().map(ActionId).collect();
        Ok(self.core.undo_all(&actions)?)
    }

    /// Undo an action that has not been sent to the server yet.
    ///
    /// Returns true when it was undone, false when it was already sent.
    pub fn undo(&self, action_id: i64) -> Result<bool> {
        Ok(self.core.undo(ActionId(action_id))?)
    }

    /// Save a draft so it survives closing the window or the app.
    ///
    /// Inputs: the id returned by an earlier save of the same draft (or
    /// `None` the first time) and the draft. A draft answering a message
    /// opened from a file keeps that link in memory only, while the app
    /// runs (see [`Rimu::open_message_file`]). Returns the draft id.
    pub fn save_draft(&self, draft_id: Option<i64>, draft: DraftInfo) -> Result<i64> {
        Ok(self.core.save_draft(draft_id.map(DraftId), &draft_content(draft), unix_now())?.0)
    }

    /// Saved drafts, most recently edited first. A draft that answers or
    /// forwards a message file still open names it, with the file row's
    /// negative thread id.
    pub fn drafts(&self) -> Result<Vec<DraftEntry>> {
        let drafts = self.core.drafts()?;
        Ok(drafts
            .into_iter()
            .map(|d| DraftEntry {
                id: d.id.0,
                account_id: d.account.0,
                to: d.to,
                subject: d.subject,
                preview: d.preview,
                updated_at: d.updated_at,
                in_reply_to: d.in_reply_to,
                reply_thread_id: d.reply_thread,
                forward_of: d.forward_of,
                forward_thread_id: d.forward_thread,
            })
            .collect())
    }

    /// The saved draft to open for a message that sits in a Drafts mailbox.
    ///
    /// Input: the message (a row of a list or thread). A draft written in
    /// Rimu gives its saved draft; a draft written in another mail client
    /// is first turned into a saved draft (its text becomes the Markdown
    /// body). Returns the draft id for [`Rimu::load_draft`], or `None` when
    /// the message is not a draft.
    pub fn draft_for_message(&self, message_id: u64) -> Result<Option<i64>> {
        Ok(self.core.edit_draft_message(message_id)?.map(|id| id.0))
    }

    /// Load a saved draft to continue editing it. Its `in_reply_to` and
    /// `forward_of` name a message file while that file is open.
    /// While an account is being removed, opening one of its drafts keeps it ([`Rimu::left_drafts`]).
    pub fn load_draft(&self, draft_id: i64) -> Result<DraftInfo> {
        self.opened.note(DraftId(draft_id));
        let d = self.core.draft(DraftId(draft_id))?;
        let forward_of = self.saved_forward_of(draft_id)?;
        Ok(self.stored_answering_info(d, forward_of))
    }

    /// Link a saved forward draft to the message it was started from, so it
    /// is found again on that conversation; `None` clears the link.
    ///
    /// Inputs: the draft id and the message id (a message file's link is
    /// kept in memory only). Fails when the draft does not exist.
    pub fn set_draft_forward_of(&self, draft_id: i64, message_id: Option<u64>) -> Result<()> {
        Ok(self.core.set_draft_forward_of(DraftId(draft_id), message_id)?)
    }

    /// Whether a saved draft is still the message that was taken back
    /// out of the Outbox (Cancel): not changed since.
    ///
    /// Input: the draft id. Returns `false` for any other draft and for
    /// one that does not exist.
    pub fn draft_is_cancelled_message(&self, draft_id: i64) -> Result<bool> {
        Ok(self.core.store().draft_cancelled_sign(DraftId(draft_id))?.is_some())
    }

    /// Delete a saved draft. Returns true if it existed.
    pub fn delete_draft(&self, draft_id: i64) -> Result<bool> {
        Ok(self.core.store().delete_draft(DraftId(draft_id))?)
    }

    /// Queue a message for sending. Returns the outbox id for [`Rimu::outgoing_to_draft`].
    ///
    /// Inputs: the draft, its draft id if it was saved, and how many seconds
    /// the message waits in the outbox before it may be sent (the undo-send
    /// delay; 0 sends at the next delivery). The message is queued and the
    /// saved draft deleted in one step: on an error neither happened. Undo the
    /// send with [`Rimu::outgoing_to_draft`], which makes it a saved draft
    /// again in one step too. A draft that names the sender its editor showed
    /// ([`DraftInfo::expected_sender`]) is queued from that one or not at all.
    pub fn send(&self, draft: DraftInfo, saved_draft_id: Option<i64>, undo_seconds: u32) -> Result<i64> {
        let expected = draft.expected_sender.clone().map(Into::into);
        let attached = attached_files(&draft.attachments);
        let draft = self.core_draft(draft, saved_draft_id)?;
        let undo = Duration::from_secs(u64::from(undo_seconds));
        let saved = saved_draft_id.map(DraftId);
        Ok(self.core.send_as_shown(&draft, undo, saved, expected.as_ref(), &attached)?.0)
    }

    /// Take a message back out of the outbox and keep nothing of it: for one
    /// the user did not write (an unsubscribe message). Text of the user's is
    /// taken back with [`Rimu::outgoing_to_draft`]. Returns false if it was
    /// already sent.
    pub fn cancel_send(&self, outbox_id: i64) -> Result<bool> {
        Ok(self.core.cancel_send(OutboxId(outbox_id))?)
    }

    /// Everything still waiting to go out, across accounts, newest first:
    /// queued messages, messages being sent and failed ones.
    pub fn waiting_outbox(&self) -> Result<Vec<OutboxEntry>> {
        Ok(self.core.store().waiting_outgoing()?.into_iter().map(OutboxEntry::from).collect())
    }

    /// The replies and forwards of a conversation still waiting to go out
    /// (queued, being sent or failed), oldest first, for its "Outgoing message" rows.
    ///
    /// Input: the thread id from a row. Messages the server has accepted are
    /// not listed: they are in [`Rimu::thread_messages`] (filed in Sent locally).
    pub fn thread_outgoing(&self, thread_id: i64) -> Result<Vec<OutboxEntry>> {
        let items = self.core.store().outgoing_in_thread(ThreadId(thread_id))?;
        Ok(items.into_iter().map(OutboxEntry::from).collect())
    }

    /// The conversation a waiting outgoing message belongs to.
    ///
    /// Input: the outbox id. Returns the thread id, or `None` for mail that
    /// starts a conversation or an entry that is gone.
    pub fn outgoing_thread(&self, outbox_id: i64) -> Result<Option<i64>> {
        Ok(self.core.store().outgoing_thread(OutboxId(outbox_id))?.map(|t| t.0))
    }

    /// A waiting outgoing message as it will be sent, for the Outbox reading
    /// pane. Returns `None` when it is gone (sent or cancelled).
    pub fn outgoing_message(&self, outbox_id: i64) -> Result<Option<OutgoingMessage>> {
        Ok(self.core.outgoing_view(OutboxId(outbox_id))?.map(|view| OutgoingMessage {
            quoted_needs_light_paper: view.quoted.as_ref().is_some_and(|quoted| match quoted.dark_mode {
                rimu_core::DarkModeBody::FollowsApp => false,
                rimu_core::DarkModeBody::LightPaper => true,
            }),
            quoted_kind: view.quoted.as_ref().map(|quoted| quoted.kind.into()),
            quoted_sender: view.quoted.as_ref().map(|quoted| quoted.sender.clone()).unwrap_or_default(),
            quoted_date: view.quoted.as_ref().and_then(|quoted| quoted.date),
            quoted_document: view.quoted.map(|quoted| quoted.document),
            document: view.document,
            to: view.to.into_iter().map(Person::from).collect(),
            cc: view.cc.into_iter().map(Person::from).collect(),
            bcc: view.bcc,
            attachments: view
                .attachments
                .into_iter()
                .map(|a| AttachmentInfo { filename: a.filename.unwrap_or_default(), mime: a.mime, size: a.size })
                .collect(),
        }))
    }

    /// An inline image of a waiting outgoing message, for the web view.
    pub fn outgoing_inline_image(&self, outbox_id: i64, content_id: String) -> Result<Option<InlineImage>> {
        Ok(self
            .core
            .outgoing_inline_image(OutboxId(outbox_id), &content_id)?
            .map(|part| InlineImage { mime: part.mime, data: part.data }))
    }

    /// One regular attachment of a waiting outgoing message, to open or save.
    pub fn outgoing_attachment(&self, outbox_id: i64, index: u32) -> Result<Option<AttachmentFile>> {
        Ok(self.core.outgoing_attachment(OutboxId(outbox_id), index as usize)?.map(|file| AttachmentFile {
            filename: file.filename,
            mime: file.mime,
            data: file.data,
        }))
    }

    /// Make a waiting message due at once and clear a permanent failure, so
    /// the next [`Rimu::deliver`] tries it again (the Outbox "Retry").
    /// Returns false when it is no longer waiting.
    pub fn retry_send(&self, outbox_id: i64) -> Result<bool> {
        Ok(self.core.store().retry_outgoing(OutboxId(outbox_id))?)
    }

    /// Take a waiting message out of the outbox and turn it back into a saved
    /// draft (Undo Send, the Outbox "Edit", and "Cancel", which moves it to
    /// Drafts), in one step: at no moment is it stored nowhere.
    /// Returns the draft as it was saved, or `None` when the
    /// message has already been sent or cancelled. Fails, leaving no draft,
    /// while the message is being sent.
    pub fn outgoing_to_draft(&self, outbox_id: i64) -> Result<Option<TakenBack>> {
        let taken = self.core.take_back_outgoing(OutboxId(outbox_id))?;
        Ok(taken.map(|(id, content)| TakenBack {
            draft_id: id.0,
            // With the links of the saved draft, unless it is gone again
            // already: its account was removed.
            draft: self.load_draft(id.0).unwrap_or_else(|_| self.stored_answering_info(content, None)),
        }))
    }

    /// The outbox of an account, oldest first.
    pub fn outbox(&self, account_id: i64) -> Result<Vec<OutboxEntry>> {
        Ok(self.core.store().outbox(AccountId(account_id))?.into_iter().map(OutboxEntry::from).collect())
    }

    /// Run one sync round for an account: send due mail, replay queued
    /// actions, download changes, and index what arrived. While it runs, the
    /// observer receives [`CoreEvent::SyncProgress`] after every batch.
    ///
    /// Inputs: the account and its secret from the Keychain: the password, or
    /// for a Google account the refresh token (the core never stores either). Blocks until the round is done.
    /// A failure to send the due mail does not fail the round: it comes back
    /// in [`SyncSummary::send_error`]. A round of an account that is being
    /// removed ([`Rimu::remove_account`]) stops at its next network wait,
    /// once a message being handed to the server is through, or
    /// does not start, with a `NotFound` error.
    pub fn sync(&self, account_id: i64, secret: String) -> Result<SyncSummary> {
        let _running = self.work.begin(account_id)?;
        let account = self.core.store().account(AccountId(account_id))?;
        let credentials = self.credential_source(account.auth.into(), secret)?;
        // Index each batch as it lands and tell the app, so mail shows up and
        // is searchable while a long first sync is still running.
        let indexed_during = std::sync::atomic::AtomicUsize::new(0);
        let on_progress = |progress: &rimu_sync::SyncProgress| {
            // A removal waits for this round: it leaves the rest to later calls.
            let removing = || self.work.is_removing(account_id);
            let indexed = tokio::task::block_in_place(|| self.refill.index_waiting(&self.core, INDEX_BATCH, &removing));
            indexed_during.fetch_add(indexed.unwrap_or(0), std::sync::atomic::Ordering::Relaxed);
            let target = lock(&self.observer).clone();
            if let Some(target) = target {
                target.on_event(CoreEvent::SyncProgress {
                    account_id,
                    mailbox: rimu_store::decode_mailbox_name(&progress.mailbox),
                    done: progress.done,
                    total: progress.total,
                });
            }
        };
        let round = rimu_sync::run_account_with(&self.core, &account, credentials.as_ref(), &on_progress);
        let report =
            self.runtime.block_on(self.unless_removed(account_id, round)).ok_or_else(account_work::being_removed)??;
        let indexed = indexed_during.load(std::sync::atomic::Ordering::Relaxed)
            + self.refill.index_waiting(&self.core, INDEX_BATCH, &|| false)?;
        let rules = rules::rule_runs_for(&self.core, account.id, &report.sync.rules);
        Ok(SyncSummary {
            rules,
            sent: report.sent.sent as u32,
            send_failures: report.sent.failed as u32,
            new_messages: report.sync.new_messages as u32,
            actions_applied: report.sync.actions_applied as u32,
            actions_rejected: report.sync.actions_rejected as u32,
            indexed: indexed as u32,
            send_error: report.send_error,
            sent_copies_unreadable: report.sync.sent_copies_unreadable.iter().map(|id| id.0).collect(),
            copies_left: report.sync.copies_left.iter().map(|mailbox| mailbox.0).collect(),
            // Last: each is told once, and nothing after this fails.
            lost_undos: lost_undos::take(self.core.store(), account.id)?,
        })
    }

    /// Send an account's due mail and apply its due actions (archive,
    /// trash, flags) on the server now, without syncing any mailbox.
    ///
    /// A sync round does both only when it starts, so during a long round
    /// the app calls this to keep sending and archiving prompt: a few
    /// seconds after a message or an action is queued (their undo delay) and
    /// on its regular schedule. It is safe to call while a round of the same
    /// account is running. Inputs: the account and its secret. Blocks on the
    /// network; call it off the main thread. Returns what was done; a
    /// failure to send does not fail the pass but is in
    /// [`DeliverySummary::send_error`]. A pass of an account that is being
    /// removed stops at its next network wait, or does not start, with a
    /// `NotFound` error, as [`Rimu::sync`].
    pub fn deliver(&self, account_id: i64, secret: String) -> Result<DeliverySummary> {
        let _running = self.work.begin(account_id)?;
        let account = self.core.store().account(AccountId(account_id))?;
        let credentials = self.credential_source(account.auth.into(), secret)?;
        let pass = rimu_sync::deliver_account(&self.core, &account, credentials.as_ref());
        let report =
            self.runtime.block_on(self.unless_removed(account_id, pass)).ok_or_else(account_work::being_removed)??;
        Ok(DeliverySummary {
            sent: report.sent.sent as u32,
            send_failures: report.sent.failed as u32,
            actions_applied: report.actions.applied as u32,
            actions_rejected: report.actions.rejected as u32,
            send_error: report.send_error,
            // Last: each is told once, and nothing after this fails.
            lost_undos: lost_undos::take(self.core.store(), account.id)?,
        })
    }

    /// Create a folder (a label on Gmail) on an account's server.
    ///
    /// Inputs: the account, its secret and the name as typed; a name with
    /// the server's separator in it ("Clients/Acme") makes a nested one.
    /// Blocks on the network; call it off the main thread. Returns the new
    /// mailbox's id, usable at once as a move destination or a label; an
    /// empty name or one the server refuses is an error.
    pub fn create_mailbox(&self, account_id: i64, secret: String, name: String) -> Result<i64> {
        let account = self.core.store().account(AccountId(account_id))?;
        let credentials = self.credential_source(account.auth.into(), secret)?;
        let created =
            self.runtime.block_on(rimu_sync::create_mailbox(&self.core, &account, credentials.as_ref(), &name))?;
        Ok(created.0)
    }

    /// Embed a few of the newest indexed messages that have no vectors yet,
    /// for search by meaning.
    ///
    /// Input: the most messages to embed in this call. Call it repeatedly
    /// from a low-priority background thread, never the main thread: the
    /// first call that has work loads the embedding model from disk (it is
    /// never downloaded here: [`Rimu::download_search_model`] does that
    /// before search by meaning can be on), and each message takes about
    /// 50 ms of one core. The
    /// model runs on the calling thread, so the thread's priority is the
    /// work's priority. Vectors are saved before the call returns, so the
    /// work continues where it stopped after a restart, and a search that
    /// starts meanwhile goes first. Returns what was embedded and what is
    /// left; all zeros when semantic search is off.
    pub fn embed_step(&self, max_messages: u32) -> Result<EmbedProgress> {
        let step = self.core.embed_step(max_messages as usize)?;
        Ok(EmbedProgress { embedded: step.embedded, remaining: step.remaining, indexed: step.indexed })
    }
}

impl Rimu {
    /// Search hits with where they are: the mailbox to act on and every
    /// mailbox that holds a copy.
    ///
    /// Input: the rows. Returns them in the same order, or a storage error.
    fn with_places(&self, mut rows: Vec<MessageRow>) -> Result<Vec<MessageRow>> {
        let ids: Vec<u64> = rows.iter().map(|row| row.id).collect();
        let mut holding = self.core.store().mailboxes_holding(&ids)?;
        for row in &mut rows {
            row.mailbox_id = self.core.default_mailbox(row.id)?.map(|m| m.0);
            row.mailbox_ids = holding.remove(&row.id).unwrap_or_default().into_iter().map(|m| m.0).collect();
        }
        Ok(rows)
    }

    /// Run an account's work that may send mail until it ends or the
    /// account's removal starts, which lets a message that is being handed to
    /// the server end first, for [`account_work::SENDING_LIMIT`] at most.
    ///
    /// Inputs: the account and the work. Returns the work's output, or
    /// `None` when it was stopped.
    async fn unless_removed<T>(&self, account_id: i64, work: impl std::future::Future<Output = T>) -> Option<T> {
        let is_sending = || tokio::task::block_in_place(|| self.is_sending(account_id));
        self.work.unless_removed_or_sending(account_id, work, is_sending, account_work::SENDING_LIMIT).await
    }

    /// Whether a message of an account is being handed to the server.
    ///
    /// Input: the account. An outbox that cannot be read counts as yes: the
    /// wait for it has a limit.
    fn is_sending(&self, account_id: i64) -> bool {
        let Ok(items) = self.core.store().outbox(AccountId(account_id)) else { return true };
        items.iter().any(|item| match item.state {
            OutboxState::Sending => true,
            OutboxState::Queued | OutboxState::Sent | OutboxState::Failed => false,
        })
    }

    /// A reply or forward the core prepared, for the app.
    ///
    /// Input: the core's draft. Returns its record, which says whether it
    /// answers encrypted mail.
    fn answering_info(&self, draft: Draft) -> DraftInfo {
        let answered = draft.forward_of.or(draft.in_reply_to);
        let answers_encrypted =
            self.core.draft_answers_encrypted(answered, draft.quoted.is_some(), &draft.markdown, draft.encrypt);
        DraftInfo { answers_encrypted, ..draft_info(draft) }
    }

    /// A stored draft, for the app.
    ///
    /// Inputs: the draft's content and the message it forwards, if any.
    /// Returns its record, which says whether it answers encrypted mail.
    fn stored_answering_info(&self, content: rimu_store::DraftContent, forward_of: Option<u64>) -> DraftInfo {
        let answered = forward_of.or(content.in_reply_to);
        let answers_encrypted =
            self.core.draft_answers_encrypted(answered, content.quoted.is_some(), &content.markdown, content.encrypt);
        DraftInfo { forward_of, answers_encrypted, ..stored_draft_info(content) }
    }

    /// The message a saved draft forwards, if it is a forward started from one.
    ///
    /// Input: the draft id, also of one without an account. Returns the
    /// message id, or `None` (also for an unknown draft).
    fn saved_forward_of(&self, draft_id: i64) -> Result<Option<u64>> {
        let drafts = self.core.drafts()?;
        match drafts.into_iter().find(|d| d.id == DraftId(draft_id)) {
            Some(draft) => Ok(draft.forward_of),
            None => Ok(self.core.store().left_draft_forward_of(DraftId(draft_id))?),
        }
    }

    /// Turn a draft from the app into the core's, for sending.
    ///
    /// Inputs: the draft and its saved draft id, through which a forward
    /// started from a message keeps that message when the app does not
    /// name it. Returns the core draft, or a storage error.
    fn core_draft(&self, draft: DraftInfo, saved_draft_id: Option<i64>) -> Result<Draft> {
        let addresses =
            |list: Vec<String>| list.into_iter().map(|email| Address { name: None, email: Some(email) }).collect();
        let forward_of = match (draft.forward_of, saved_draft_id) {
            (Some(source), _) => Some(source),
            (None, Some(id)) => self.saved_forward_of(id)?,
            (None, None) => None,
        };
        let draft = Draft {
            account: AccountId(draft.account_id),
            from: draft.from_address,
            to: addresses(draft.to),
            cc: addresses(draft.cc),
            bcc: addresses(draft.bcc),
            subject: draft.subject,
            markdown: draft.markdown,
            in_reply_to: draft.in_reply_to,
            forward_of,
            quoted: draft.quoted.map(Into::into),
            attachments: draft
                .attachments
                .into_iter()
                .map(|f| OutgoingAttachment {
                    filename: f.filename,
                    mime: f.mime,
                    data: f.data,
                    inline_cid: f.inline_cid,
                })
                .collect(),
            encrypt: draft.encrypt,
            may_hold_original: draft.may_hold_original,
            adds_signature: draft.adds_signature,
        };
        Ok(draft)
    }

    /// List conversations in a scope as rows.
    ///
    /// Inputs: the scope, the offset and the limit. Returns one row per thread.
    fn conversations(&self, scope: Scope<'_>, offset: u32, limit: u32) -> Result<Vec<MessageRow>> {
        let rows = self.core.store().list_conversations(scope, offset as usize, limit as usize)?;
        Ok(rows.into_iter().map(MessageRow::from).collect())
    }

    /// List conversations in a scope under quick filters, as rows.
    ///
    /// Inputs: the scope, the filters, the threads listed whether they match
    /// or not, the offset and the limit. Returns one row per listed thread.
    fn conversations_filtered(
        &self,
        scope: Scope<'_>,
        filter: ListFilter,
        keep_threads: Vec<i64>,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<MessageRow>> {
        let keep: Vec<ThreadId> = keep_threads.into_iter().map(ThreadId).collect();
        let rows = self.core.store().list_conversations_filtered(
            scope,
            filter.into(),
            &keep,
            offset as usize,
            limit as usize,
        )?;
        Ok(rows.into_iter().map(MessageRow::from).collect())
    }

    /// Move a conversation's messages in a mailbox to the mailbox with a role.
    ///
    /// Inputs: the mailbox, the thread and the role. Returns the action ids.
    fn move_thread(&self, mailbox_id: i64, thread_id: i64, role: MailboxRole) -> Result<Vec<i64>> {
        let actions =
            self.core.move_thread_to_role(MailboxId(mailbox_id), ThreadId(thread_id), role, DEFAULT_UNDO_WINDOW)?;
        Ok(actions.into_iter().map(|a| a.0).collect())
    }

    /// The Google OAuth client, if one is configured (see [`OAuthClient::google`]).
    fn google_client(&self) -> Option<OAuthClient> {
        OAuthClient::google(&self.data_dir)
    }

    /// Where connections for an account get their credential.
    ///
    /// Inputs: how the account signs in and its secret from the Keychain (a
    /// password, or a Google or Microsoft refresh token). Returns a fixed
    /// password, or a source that trades the refresh token for access tokens
    /// and caches them (one source per sign-in, so access tokens are reused
    /// across calls); an `Invalid` error when the provider's sign-in is not
    /// configured.
    fn credential_source(&self, auth: AuthMethod, secret: String) -> Result<Arc<dyn CredentialSource>> {
        let (provider, client) = match auth {
            AuthMethod::Password => return Ok(Arc::new(Credential::Password(secret))),
            AuthMethod::Google => (OAuthProvider::google(), self.google_client().ok_or_else(not_configured)?),
            AuthMethod::Microsoft => {
                (OAuthProvider::microsoft(), self.microsoft_client().ok_or_else(microsoft_not_configured)?)
            }
        };
        Ok(self.oauth_sources.source(auth, &secret, || OAuthCredentials::new(provider, client, secret.clone())))
    }

    /// The Microsoft OAuth client, if one is configured (see [`OAuthClient::microsoft`]).
    fn microsoft_client(&self) -> Option<OAuthClient> {
        OAuthClient::microsoft(&self.data_dir)
    }

    /// Set or clear one flag on a message.
    ///
    /// Inputs: the mailbox, the message, the flag and whether to set it.
    /// Returns the action id, or `None` if nothing changed.
    fn flag(&self, mailbox_id: i64, message_id: u64, flag: Flags, on: bool) -> Result<Option<i64>> {
        let none = Flags::default();
        let (add, remove) = if on { (flag, none) } else { (none, flag) };
        let action = self.core.set_flags(MailboxId(mailbox_id), message_id, add, remove, DEFAULT_UNDO_WINDOW)?;
        Ok(action.map(|id| id.0))
    }

    /// Move a message to the mailbox with a role.
    ///
    /// Inputs: the mailbox, the message and the role. Returns the action id.
    fn move_to(&self, mailbox_id: i64, message_id: u64, role: MailboxRole) -> Result<i64> {
        Ok(self.core.move_to_role(MailboxId(mailbox_id), message_id, role, DEFAULT_UNDO_WINDOW)?.0)
    }
}

/// The total size of the files under a directory, in bytes.
///
/// Input: the directory. Entries that cannot be read (for example a file
/// deleted meanwhile) count as zero; symbolic links are not followed.
fn directory_size(dir: &Path) -> u64 {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return 0;
    };
    entries
        .flatten()
        .map(|entry| match entry.file_type() {
            Ok(kind) if kind.is_dir() => directory_size(&entry.path()),
            Ok(kind) if kind.is_file() => entry.metadata().map_or(0, |meta| meta.len()),
            Ok(_) | Err(_) => 0,
        })
        .sum()
}

/// Files converted per step of the background compression pass.
const COMPRESSION_BATCH: usize = 50;

/// Check the sidebar's counters against the stored mail once, on a
/// background thread, and repair them where they differ.
///
/// Input: the core. The counters follow the mail by themselves; this launch
/// check is the safety net (see `Store::recount_counts`). A repair or a
/// failure is logged; the counters stay usable either way.
fn recount_in_background(core: Arc<Core>) {
    let spawned = std::thread::Builder::new().name("rimu-recount".to_string()).spawn(move || {
        match core.store().recount_counts() {
            Ok(0) => {}
            Ok(fixed) => tracing::warn!("sidebar counters were off: repaired {fixed} rows"),
            Err(error) => tracing::warn!("checking the sidebar counters failed: {error}"),
        }
    });
    if let Err(error) = spawned {
        tracing::warn!("could not start checking the sidebar counters: {error}");
    }
}

/// Compress raw message files stored before compression, on a background thread.
///
/// Input: the core. Works through the store in small batches with a short
/// pause between them, so reading mail and syncing are not held up, and
/// stops when nothing plain is left or on the first error (the next launch
/// continues; every file is readable in either form meanwhile).
fn compress_in_background(core: Arc<Core>) {
    let spawned = std::thread::Builder::new().name("rimu-compress".to_string()).spawn(move || loop {
        match core.store().compress_stored_messages(COMPRESSION_BATCH) {
            Ok(pass) if pass.more => std::thread::sleep(Duration::from_millis(20)),
            Ok(_) => return,
            Err(error) => {
                tracing::warn!("compressing stored messages stopped: {error}");
                return;
            }
        }
    });
    if let Err(error) = spawned {
        tracing::warn!("could not start compressing stored messages: {error}");
    }
}

/// A draft of the app's as the store keeps it.
///
/// Input: the draft. What it forwards is not part of the result.
fn draft_content(draft: DraftInfo) -> DraftContent {
    DraftContent {
        account: AccountId(draft.account_id),
        from: draft.from_address,
        to: draft.to,
        cc: draft.cc,
        bcc: draft.bcc,
        subject: draft.subject,
        markdown: draft.markdown,
        in_reply_to: draft.in_reply_to,
        quoted: draft.quoted.map(Into::into),
        attachments: draft
            .attachments
            .into_iter()
            .map(|f| DraftAttachment {
                filename: f.filename,
                mime: f.mime,
                inline_cid: f.inline_cid,
                reduce_file_size: f.reduce_file_size,
                data: f.data,
            })
            .collect(),
        encrypt: draft.encrypt,
        may_hold_original: draft.may_hold_original,
        adds_signature: draft.adds_signature,
    }
}

/// Convert a stored draft for the bridge.
///
/// Input: the draft's content, which does not say what it forwards or whether
/// it answers encrypted mail: neither does the result.
fn stored_draft_info(content: rimu_store::DraftContent) -> DraftInfo {
    DraftInfo {
        account_id: content.account.0,
        from_address: content.from,
        to: content.to,
        cc: content.cc,
        bcc: content.bcc,
        subject: content.subject,
        markdown: content.markdown,
        in_reply_to: content.in_reply_to,
        forward_of: None,
        attachments: content
            .attachments
            .into_iter()
            .map(|a| DraftFile {
                filename: a.filename,
                mime: a.mime,
                data: a.data,
                inline_cid: a.inline_cid,
                reduce_file_size: a.reduce_file_size,
                original: None,
            })
            .collect(),
        quoted: content.quoted.map(Into::into),
        adds_signature: content.adds_signature,
        expected_sender: None,
        answers_encrypted: false,
        encrypt: content.encrypt,
        may_hold_original: content.may_hold_original,
    }
}

/// Convert a core draft for the bridge.
///
/// Input: the draft. Addresses without an e-mail part are dropped.
fn draft_info(draft: rimu_core::Draft) -> DraftInfo {
    let emails = |list: Vec<Address>| list.into_iter().filter_map(|a| a.email).collect();
    DraftInfo {
        account_id: draft.account.0,
        from_address: draft.from,
        to: emails(draft.to),
        cc: emails(draft.cc),
        bcc: emails(draft.bcc),
        subject: draft.subject,
        markdown: draft.markdown,
        in_reply_to: draft.in_reply_to,
        forward_of: draft.forward_of,
        attachments: draft.attachments.into_iter().map(DraftFile::from).collect(),
        quoted: draft.quoted.map(Into::into),
        adds_signature: draft.adds_signature,
        expected_sender: None,
        answers_encrypted: false,
        encrypt: draft.encrypt,
        may_hold_original: draft.may_hold_original,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rimu_core::{ActionActivity, RuleActivity, RulesReport};
    use rimu_store::{Location, RuleAction, RuleId};

    /// A live sync is announced when mail changed or a rule matched, and a
    /// run of the rules alone is not dropped.
    #[test]
    fn a_live_sync_with_only_rules_is_announced() {
        /// A report of one rule that matched two messages and starred `acted` of them.
        fn rules(acted: usize) -> RulesReport {
            RulesReport {
                checked: 2,
                rules: vec![RuleActivity {
                    rule: RuleId(4),
                    name: "GitHub".into(),
                    matched: 2,
                    acted,
                    actions: vec![ActionActivity { action: RuleAction::Star, applied: acted, overridden: 0 }],
                    skipped: None,
                }],
                blocked: 0,
            }
        }
        let run = |acted: u32| RuleRun { rule_id: 4, name: "GitHub".into(), matched: 2, acted, skipped: None };
        let quiet = rimu_sync::SyncReport::default();
        assert_eq!(synced_events(1, &quiet, Vec::new()), Vec::new());

        let mail = rimu_sync::SyncReport { downloaded: 2, new_messages: 2, ..Default::default() };
        assert_eq!(
            synced_events(1, &mail, Vec::new()),
            vec![CoreEvent::MailChanged { account_id: 1, new_messages: 2 }]
        );

        // Nothing was downloaded, but the rules ran on mail stored earlier.
        let only_rules = rimu_sync::SyncReport { rules: rules(2), ..Default::default() };
        assert_eq!(
            synced_events(1, &only_rules, rules::rule_runs(&only_rules.rules, &[])),
            vec![
                CoreEvent::MailChanged { account_id: 1, new_messages: 0 },
                CoreEvent::RulesRan { account_id: 1, rules: vec![run(2)] },
            ]
        );

        // A rule that matched and changed nothing is reported without a list refresh.
        let matched_only = rimu_sync::SyncReport { rules: rules(0), ..Default::default() };
        assert_eq!(
            synced_events(1, &matched_only, rules::rule_runs(&matched_only.rules, &[])),
            vec![CoreEvent::RulesRan { account_id: 1, rules: vec![run(0)] }]
        );
    }

    /// Mailbox names reach the app readable, not in the server's modified UTF-7.
    #[test]
    fn mailbox_names_are_decoded_for_the_app() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        store.upsert_mailbox(account, "&BCEERwQ1BEIEMA-/2026", None).unwrap();
        store.upsert_mailbox(account, "R&-D", None).unwrap();
        let mut names: Vec<String> = rimu.mailboxes(account.0).unwrap().into_iter().map(|m| m.name).collect();
        names.sort();
        assert_eq!(names, vec!["INBOX", "R&D", "Счета/2026"]);
    }

    /// A search hit says where every copy of it is: on Gmail in All Mail and
    /// its labels, and after "Archive" at once in the archive, while there is
    /// no confirmed copy to act on. Other lists leave it empty.
    #[test]
    fn a_search_hit_names_the_mailboxes_that_hold_it() {
        /// The mailbox to act on and the holding mailboxes of the one hit for a word.
        fn found(rimu: &Rimu, word: &str) -> (Option<i64>, Vec<i64>) {
            let mut rows = rimu.search(word.into(), 0, 10).unwrap().rows;
            assert_eq!(rows.len(), 1, "{word}");
            let row = rows.remove(0);
            (row.mailbox_id, row.mailbox_ids)
        }
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let work = store.add_account("me@work.example", "Me").unwrap();
        let inbox = store.upsert_mailbox(work, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let archive = store.upsert_mailbox(work, "Archive", Some(MailboxRole::Archive)).unwrap();
        let gmail = store.add_account("me@gmail.com", "Me").unwrap();
        let all = store.upsert_mailbox(gmail, "[Gmail]/All Mail", Some(MailboxRole::All)).unwrap();
        let label = store.upsert_mailbox(gmail, "Clients/Acme", None).unwrap();
        for (uid, subject, mailboxes) in [(1, "Invoice", vec![inbox]), (2, "Contract", vec![all, label])] {
            let raw = format!("Message-ID: <{uid}@x>\r\nFrom: a@example.com\r\nSubject: {subject}\r\n\r\ntext\r\n");
            for mailbox in mailboxes {
                let location = Location { mailbox, uid, flags: Flags::default(), modseq: None };
                rimu.core.ingest(&location, raw.as_bytes()).unwrap();
            }
        }
        while rimu.core.index_pending(10).unwrap() > 0 {}

        assert_eq!(found(&rimu, "contract").1, vec![all.0, label.0]);
        assert_eq!(found(&rimu, "invoice"), (Some(inbox.0), vec![inbox.0]));
        let listed = rimu.messages(inbox.0, 0, 10).unwrap().remove(0);
        assert!(listed.mailbox_ids.is_empty(), "only search says it");

        let action = rimu.archive(inbox.0, listed.id).unwrap();
        assert_eq!(found(&rimu, "invoice"), (None, vec![archive.0]), "the server has not confirmed it");
        assert!(rimu.undo(action).unwrap());
        assert_eq!(found(&rimu, "invoice"), (Some(inbox.0), vec![inbox.0]));
    }

    /// Asked about a message, a search gives the row it lists, without the
    /// excerpt, and leaves out one that was moved out of its reach.
    #[test]
    fn a_search_is_asked_about_one_message() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let work = store.add_account("me@work.example", "Me").unwrap();
        let inbox = store.upsert_mailbox(work, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let archive = store.upsert_mailbox(work, "Archive", Some(MailboxRole::Archive)).unwrap();
        store.upsert_mailbox(work, "Trash", Some(MailboxRole::Trash)).unwrap();
        for uid in [1, 2] {
            let raw = format!("Message-ID: <{uid}@x>\r\nFrom: a@example.com\r\nSubject: Invoice {uid}\r\n\r\ntext\r\n");
            let location = Location { mailbox: inbox, uid, flags: Flags::default(), modseq: None };
            rimu.core.ingest(&location, raw.as_bytes()).unwrap();
        }
        while rimu.core.index_pending(10).unwrap() > 0 {}
        let among = |query: &str, ids: &[u64]| {
            rimu.search_among(query.into(), SearchSort::Relevance, 0, ids.to_vec(), Vec::new()).unwrap()
        };

        let mut listed = rimu.search("invoice".into(), 0, 10).unwrap().rows;
        listed.sort_by_key(|row| row.id);
        let ids: Vec<u64> = listed.iter().map(|row| row.id).collect();
        let plain: Vec<MessageRow> = listed.into_iter().map(|row| MessageRow { snippet: Vec::new(), ..row }).collect();
        assert_eq!(among("invoice", &ids), plain);
        assert_eq!(among("invoice", &ids[1..]), plain[1..]);
        let read = AssumedFlags { message_id: ids[0], read: Some(true), starred: None };
        let assuming = |query: &str, assumed| {
            rimu.search_among(query.into(), SearchSort::NewestFirst, 0, ids.clone(), vec![assumed]).unwrap()
        };
        let if_read = assuming("invoice is:unread", read.clone());
        assert_eq!(if_read, plain[1..]);
        let if_read = assuming("invoice is:read", read);
        assert_eq!(if_read, plain[..1], "with the flags it really has");

        rimu.archive(inbox.0, ids[0]).unwrap();
        let archived = among("invoice", &ids).remove(0);
        assert_eq!((archived.mailbox_id, archived.mailbox_ids), (None, vec![archive.0]), "as it is now");
        assert_eq!(among("invoice in:inbox", &ids), plain[1..]);
        rimu.trash(inbox.0, ids[1]).unwrap();
        assert!(among("invoice", &ids[1..]).is_empty());
        assert_eq!(among("invoice in:all", &ids[1..]).len(), 1);
    }

    /// An account's signature choices reach the app, start as "sign
    /// everything, after the text", and are stored when the app sets them.
    #[test]
    fn signature_choices_cross_the_bridge_both_ways() {
        /// The four choices of the first account, as the app reads them.
        fn read(rimu: &Rimu) -> (bool, bool, bool, bool) {
            let account = rimu.accounts().unwrap().remove(0);
            (
                account.signature_on_new,
                account.signature_on_replies,
                account.signature_on_forwards,
                account.signature_at_end,
            )
        }
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let account = rimu.core.store().add_account("me@example.com", "Me").unwrap();
        assert_eq!(read(&rimu), (true, true, true, false));
        for (position, at_end) in [(SignaturePosition::AtEnd, true), (SignaturePosition::AfterText, false)] {
            let chosen = SignatureChoices { on_new: false, on_replies: true, on_forwards: false, position };
            rimu.set_signature_options(account.0, chosen).unwrap();
            assert_eq!(read(&rimu), (false, true, false, at_end));
        }
        let anything = SignatureChoices {
            on_new: true,
            on_replies: true,
            on_forwards: true,
            position: SignaturePosition::AfterText,
        };
        assert!(rimu.set_signature_options(account.0 + 1, anything).is_err());
    }

    /// The real embedding model, end to end: opening does not load it, a
    /// search without vectors does not either, background steps embed the
    /// mail, and a search then finds a message by meaning alone.
    ///
    /// Needs the downloaded model: run with `RIMU_TEST_MODELS=<a data
    /// directory's models folder> cargo test -p rimu-ffi --release
    /// real_model -- --ignored --nocapture`.
    #[test]
    #[ignore]
    fn real_model_embeds_in_steps_and_finds_by_meaning() {
        let models = std::env::var("RIMU_TEST_MODELS").expect("set RIMU_TEST_MODELS to a models directory");
        let dir = tempfile::tempdir().unwrap();
        std::os::unix::fs::symlink(&models, dir.path().join(MODELS_DIR)).unwrap();
        let opened = std::time::Instant::now();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), true).unwrap();
        println!("opened in {:?}", opened.elapsed());
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let mut bodies: Vec<(String, String)> = (0..39)
            .map(|i| (format!("Weekly report {i}"), format!("The sales figures for week {i} are attached. Regards.")))
            .collect();
        bodies.push((
            "Your trip".into(),
            "Your flight from Amsterdam to Tbilisi departs on Tuesday at 07:45. Check in online.".into(),
        ));
        for (uid, (subject, body)) in bodies.iter().enumerate() {
            let raw = format!("Message-ID: <{uid}@x>\r\nFrom: a@example.com\r\nSubject: {subject}\r\n\r\n{body}\r\n");
            let location = Location { mailbox: inbox, uid: uid as u32 + 1, flags: Flags::default(), modseq: None };
            rimu.core.ingest(&location, raw.as_bytes()).unwrap();
        }
        while rimu.core.index_pending(100).unwrap() > 0 {}

        let query = "plane ticket booking";
        let searched = std::time::Instant::now();
        let before = rimu.search(query.into(), 0, 10).unwrap();
        println!("search without vectors: {:?}, {} rows", searched.elapsed(), before.rows.len());
        assert!(before.rows.is_empty(), "no keyword matches and no vectors yet");

        assert_eq!(rimu.embed_step(0).unwrap(), EmbedProgress { embedded: 0, remaining: 40, indexed: 40 });
        let started = std::time::Instant::now();
        let first = rimu.embed_step(16).unwrap();
        println!("first step (loads the model): {:?}", started.elapsed());
        assert_eq!(first, EmbedProgress { embedded: 16, remaining: 24, indexed: 40 });
        let started = std::time::Instant::now();
        let mut left = first.remaining;
        while left > 0 {
            left = rimu.embed_step(16).unwrap().remaining;
        }
        println!("24 more messages: {:?}", started.elapsed());

        let searched = std::time::Instant::now();
        let after = rimu.search(query.into(), 0, 10).unwrap();
        println!("search with vectors: {:?}", searched.elapsed());
        assert_eq!(after.rows.first().map(|row| row.subject.as_str()), Some("Your trip"));
        assert!(after.rows[0].meaning_only);
    }

    #[test]
    fn highlight_words_and_marked_bodies_cross_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let raw = b"Message-ID: <1@x>\r\nFrom: Anna <anna@example.com>\r\nSubject: Invoices\r\n\r\nPlease pay the invoice.\r\n";
        rimu.core.ingest(&Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None }, raw).unwrap();
        while rimu.core.index_pending(10).unwrap() > 0 {}

        let found = rimu.search("invoce from:anna".into(), 0, 10).unwrap();
        assert!(found.highlight.subject.contains(&"invoices".to_string()));
        assert!(found.highlight.sender.contains(&"anna".to_string()));
        assert!(!found.highlight.body.contains(&"anna".to_string()));
        let parts = highlight_text("Re: Invoices".into(), found.highlight.subject.clone());
        assert_eq!(
            parts,
            vec![
                SnippetPart { text: "Re: ".into(), highlighted: false },
                SnippetPart { text: "Invoices".into(), highlighted: true },
            ]
        );
        assert!(highlight_text("Lunch".into(), found.highlight.subject.clone()).is_empty());
        let id = found.rows[0].id;
        let body = rimu.render_message_highlighted(id, false, found.highlight.body).unwrap();
        assert!(body.document.contains("the <mark class=\"rimu-match\">invoice</mark>."), "{}", body.document);
        assert_eq!(
            rimu.render_message_highlighted(id, false, Vec::new()).unwrap(),
            rimu.render_message(id, false).unwrap()
        );
    }

    #[test]
    fn blocked_senders_cross_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        assert!(rimu.blocked_senders().unwrap().is_empty());
        rimu.set_sender_blocked(" Zed@Example.com ".into(), true).unwrap();
        rimu.set_sender_blocked("anna@example.com".into(), true).unwrap();
        assert!(rimu.is_sender_blocked("ZED@example.com".into()).unwrap());
        let listed = rimu.blocked_senders().unwrap();
        let addresses: Vec<&str> = listed.iter().map(|sender| sender.address.as_str()).collect();
        assert_eq!(addresses, ["anna@example.com", "zed@example.com"]);

        let removed = listed[1].clone();
        rimu.set_sender_blocked("zed@example.com".into(), false).unwrap();
        assert!(!rimu.is_sender_blocked("zed@example.com".into()).unwrap());
        rimu.restore_blocked_sender(removed.address.clone(), removed.added_at).unwrap();
        assert_eq!(rimu.blocked_senders().unwrap(), listed, "undo puts the entry back with its time");
    }

    #[test]
    fn unsubscribing_crosses_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.org", "Me").unwrap();
        store.set_imap_server(account, "imap.gmail.com", 993).unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let newsletter = |uid: u32, links: &str| {
            let raw = format!(
                "Authentication-Results: mx.google.com; dmarc=pass header.from=news.example.com\r\n{links}\
                 Message-ID: <{uid}@news.example.com>\r\nFrom: News <news@news.example.com>\r\nTo: me@example.org\r\n\
                 Subject: News\r\n\r\nNews.\r\n"
            );
            let location = Location { mailbox: inbox, uid, flags: Flags::default(), modseq: None };
            rimu.core.ingest(&location, raw.as_bytes()).unwrap().doc_id
        };
        let by_mail = newsletter(1, "List-Unsubscribe: <mailto:leave@news.example.com?subject=stop>\r\n");
        let one_click = newsletter(
            2,
            "List-Unsubscribe: <https://news.example.com/u?secret=1>\r\nList-Unsubscribe-Post: List-Unsubscribe=One-Click\r\n",
        );
        let page = newsletter(3, "List-Unsubscribe: <https://news.example.com/page>\r\n");
        let none = newsletter(4, "");

        let offer = |id: u64| rimu.unsubscribe_offer(id).unwrap().map(|offer| offer.method);
        assert_eq!(offer(by_mail), Some(types::UnsubscribeMethod::Email { address: "leave@news.example.com".into() }));
        assert_eq!(offer(one_click), Some(types::UnsubscribeMethod::OneClick { host: "news.example.com".into() }));
        assert_eq!(
            offer(page),
            Some(types::UnsubscribeMethod::WebPage {
                url: "https://news.example.com/page".into(),
                host: "news.example.com".into()
            })
        );
        assert_eq!(rimu.unsubscribe_offer(none).unwrap(), None);
        let full = rimu.unsubscribe_offer(by_mail).unwrap().unwrap();
        assert_eq!((full.sender.as_str(), full.own_address.as_str()), ("news@news.example.com", "me@example.org"));
        assert!(full.sender_verified);
        let unconfirmed = "Message-ID: <5@news.example.com>\r\nFrom: News <news@news.example.com>\r\n\
             To: me@example.org\r\nList-Unsubscribe: <https://news.example.com/page>\r\nSubject: News\r\n\r\nNews.\r\n";
        let location = Location { mailbox: inbox, uid: 5, flags: Flags::default(), modseq: None };
        let unconfirmed = rimu.core.ingest(&location, unconfirmed.as_bytes()).unwrap().doc_id;
        assert!(!rimu.unsubscribe_offer(unconfirmed).unwrap().unwrap().sender_verified, "offered, with the flag");

        // Neither asks the network: the offers are of another kind.
        assert!(matches!(rimu.unsubscribe_one_click(by_mail), Err(RimuError::Invalid { .. })));
        assert!(matches!(rimu.unsubscribe_email(one_click, 0), Err(RimuError::Invalid { .. })));

        let outbox_id = rimu.unsubscribe_email(by_mail, 30).unwrap();
        assert_eq!(rimu.unsubscribe_requested_senders().unwrap(), ["news@news.example.com"]);
        assert!(rimu.cancel_send(outbox_id).unwrap());
        rimu.set_unsubscribe_requested("News@news.example.com".into(), false).unwrap();
        assert!(rimu.unsubscribe_requested_senders().unwrap().is_empty());
        rimu.set_unsubscribe_requested("news@news.example.com".into(), true).unwrap();
        assert_eq!(rimu.unsubscribe_requested_senders().unwrap(), ["news@news.example.com"]);
    }

    /// Mail a blocked sender's mail moved to Junk changes the lists, even
    /// when no rule ran.
    #[test]
    fn a_live_sync_that_only_moved_blocked_mail_is_announced() {
        let report =
            rimu_sync::SyncReport { rules: RulesReport { blocked: 1, ..Default::default() }, ..Default::default() };
        assert_eq!(
            synced_events(1, &report, Vec::new()),
            vec![CoreEvent::MailChanged { account_id: 1, new_messages: 0 }]
        );
    }

    #[test]
    fn sender_trust_crosses_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        store.set_imap_server(account, "imap.gmail.com", 993).unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let junk = store.upsert_mailbox(account, "[Gmail]/Spam", Some(MailboxRole::Junk)).unwrap();
        let mail = |id: &str, results: &str| {
            format!(
                "{results}Message-ID: <{id}>\r\nFrom: Anna <anna@example.com>\r\nSubject: Chart\r\n\
                 Content-Type: text/html; charset=utf-8\r\n\r\n<img src=\"https://cdn.example/chart.png\">\r\n"
            )
        };
        let pass = "Authentication-Results: mx.google.com; dmarc=pass (p=REJECT) header.from=example.com\r\n";
        let at = |mailbox, uid| Location { mailbox, uid, flags: Flags::default(), modseq: None };
        let verified = rimu.core.ingest(&at(inbox, 1), mail("1@x", pass).as_bytes()).unwrap().doc_id;
        let forged = rimu.core.ingest(&at(inbox, 2), mail("2@x", "").as_bytes()).unwrap().doc_id;
        let junked = rimu.core.ingest(&at(junk, 1), mail("3@x", pass).as_bytes()).unwrap().doc_id;
        rimu.set_remote_sender("anna@example.com".into(), true).unwrap();

        let body = |id| rimu.render_message(id, false).unwrap();
        assert_eq!(
            (body(verified).remote, body(verified).sender_trust),
            (types::RemoteLoading::AlwaysForSender, SenderTrust::Verified)
        );
        assert_eq!(
            (body(forged).remote, body(forged).sender_trust),
            (types::RemoteLoading::Blocked, SenderTrust::NotVerified)
        );
        assert_eq!(
            (body(junked).remote, body(junked).sender_trust),
            (types::RemoteLoading::Blocked, SenderTrust::Junk)
        );
        assert_eq!(rimu.render_message(forged, true).unwrap().remote, types::RemoteLoading::LoadedOnce);

        // So does what encryption adds to it.
        let mut rendered = rimu.core.render_message(verified, false).unwrap();
        for only_on_request in [false, true] {
            rendered.only_on_request = only_on_request;
            assert_eq!(types::RenderedBody::from(rendered.clone()).only_on_request, only_on_request);
        }
    }

    #[test]
    fn mail_moves_to_spam_and_back_to_the_inbox() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        for (uid, id) in [(1, "1@x"), (2, "2@x")] {
            let raw = format!(
                "Message-ID: <{id}>\r\nFrom: Anna <anna@example.com>\r\nSubject: Offer\r\n\
                 References: <1@x>\r\n\r\nBuy now.\r\n"
            );
            let at = Location { mailbox: inbox, uid, flags: Flags::default(), modseq: None };
            rimu.core.ingest(&at, raw.as_bytes()).unwrap();
        }
        let thread = rimu.mailbox_conversations(inbox.0, 0, 10).unwrap()[0].thread_id;
        let first = rimu.messages(inbox.0, 0, 10).unwrap()[0].id;

        // An account without a Spam folder has nowhere to move to.
        assert!(rimu.spam(inbox.0, first).is_err());
        assert!(rimu.spam_thread(inbox.0, thread).is_err());
        assert_eq!(rimu.messages(inbox.0, 0, 10).unwrap().len(), 2);

        let junk = store.upsert_mailbox(account, "Spam", Some(MailboxRole::Junk)).unwrap();
        let moved = rimu.spam_thread(inbox.0, thread).unwrap();
        assert_eq!(moved.len(), 2, "one action per message of the conversation");
        assert!(rimu.messages(inbox.0, 0, 10).unwrap().is_empty());
        assert_eq!(rimu.messages(junk.0, 0, 10).unwrap().len(), 2);
        assert!(rimu.undo_all(moved).unwrap());
        assert_eq!(rimu.messages(inbox.0, 0, 10).unwrap().len(), 2, "undo puts the conversation back");

        let one = rimu.spam(inbox.0, first).unwrap();
        assert_eq!((rimu.messages(inbox.0, 0, 10).unwrap().len(), rimu.messages(junk.0, 0, 10).unwrap().len()), (1, 1));
        assert!(rimu.undo(one).unwrap());

        // Mail the server filed under Spam goes back to the Inbox. (A copy
        // moved a moment ago is not on the server yet and cannot move again
        // until it is, as with every move.)
        for (uid, id) in [(7, "7@x"), (8, "8@x")] {
            let raw = format!(
                "Message-ID: <{id}>\r\nFrom: Ben <ben@example.com>\r\nSubject: Hello\r\n\
                 References: <7@x>\r\n\r\nNot spam at all.\r\n"
            );
            let at = Location { mailbox: junk, uid, flags: Flags::default(), modseq: None };
            rimu.core.ingest(&at, raw.as_bytes()).unwrap();
        }
        let filed = rimu.mailbox_conversations(junk.0, 0, 10).unwrap()[0].thread_id;
        let back = rimu.not_spam_thread(junk.0, filed).unwrap();
        assert_eq!(back.len(), 2);
        assert!(rimu.messages(junk.0, 0, 10).unwrap().is_empty());
        assert_eq!(rimu.messages(inbox.0, 0, 10).unwrap().len(), 4);
        assert!(rimu.undo_all(back).unwrap());
        let one_back = rimu.messages(junk.0, 0, 10).unwrap()[0].id;
        rimu.not_spam(junk.0, one_back).unwrap();
        assert_eq!((rimu.messages(inbox.0, 0, 10).unwrap().len(), rimu.messages(junk.0, 0, 10).unwrap().len()), (3, 1));
    }

    /// The message a conversation was opened on leaves it once it is thrown
    /// away, also while the move waits for the server; opened from there, or
    /// from an unknown mailbox, it shows it. A move to the archive hides nothing.
    #[test]
    fn a_queued_move_to_trash_leaves_the_conversation() {
        for (name, hides) in [("trash", true), ("spam", true), ("archive", false)] {
            let dir = tempfile::tempdir().unwrap();
            let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
            let store = rimu.core.store();
            let account = store.add_account("me@example.com", "Me").unwrap();
            let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
            let trash = store.upsert_mailbox(account, "Trash", Some(MailboxRole::Trash)).unwrap();
            let junk = store.upsert_mailbox(account, "Junk", Some(MailboxRole::Junk)).unwrap();
            let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
            let anna = "Message-ID: <1@x>\r\nFrom: anna@example.com\r\nSubject: Plan\r\n\r\nOne.\r\n";
            let ben = "Message-ID: <2@x>\r\nIn-Reply-To: <1@x>\r\nReferences: <1@x>\r\n\
                       From: ben@example.com\r\nSubject: Re: Plan\r\n\r\nTwo.\r\n";
            for (uid, raw) in [(1, anna), (2, ben)] {
                let at = Location { mailbox: inbox, uid, flags: Flags::default(), modseq: None };
                rimu.core.ingest(&at, raw.as_bytes()).unwrap();
            }
            let rows = rimu.messages(inbox.0, 0, 10).unwrap();
            let ben = rows.iter().find(|r| r.subject.starts_with("Re:")).unwrap();
            let shows = |from: Option<i64>| {
                let messages = rimu.thread_messages(ben.thread_id, Some(ben.id), from).unwrap();
                messages.iter().any(|r| r.id == ben.id)
            };
            assert!(shows(Some(inbox.0)), "{name}");

            let moved_to = match name {
                "trash" => rimu.trash(inbox.0, ben.id).map(|_| trash),
                "spam" => rimu.spam(inbox.0, ben.id).map(|_| junk),
                _ => rimu.archive(inbox.0, ben.id).map(|_| archive),
            }
            .unwrap();

            assert_eq!(shows(Some(inbox.0)), !hides, "{name}");
            assert!(shows(Some(moved_to.0)), "{name}");
            assert!(shows(None), "{name}");
        }
    }

    #[test]
    fn rows_bodies_actions_and_outbox_cross_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
        let raw = b"Message-ID: <1@x>\r\nFrom: Anna <anna@example.com>\r\nSubject: Invoice\r\n\r\nPlease pay.\r\n";
        rimu.core.ingest(&Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None }, raw).unwrap();
        while rimu.core.index_pending(10).unwrap() > 0 {}

        let accounts = rimu.accounts().unwrap();
        assert_eq!(rimu.account_servers(accounts[0].id).unwrap(), None, "no server configured yet");
        assert!(rimu.account_servers(999).is_err());
        assert_eq!((accounts.len(), accounts[0].email.as_str(), accounts[0].can_sync), (1, "me@example.com", false));
        let boxes = rimu.mailboxes(account.0).unwrap();
        let inbox_info = boxes.iter().find(|m| m.kind == MailboxKind::Inbox).unwrap();
        assert_eq!((inbox_info.total, inbox_info.unread), (1, 1));

        let smart = rimu.smart_mailboxes().unwrap();
        assert_eq!((smart.len(), smart[0].kind, smart[0].total, smart[0].unread), (8, SmartMailbox::AllInboxes, 1, 1));
        assert_eq!(smart.iter().map(|m| m.kind).collect::<Vec<_>>(), SMART_MAILBOXES);
        assert_eq!(rimu.smart_messages(SmartMailbox::AllInboxes, 0, 10).unwrap()[0].mailbox_id, Some(inbox.0));
        assert!(rimu.smart_messages(SmartMailbox::Starred, 0, 10).unwrap().is_empty());
        let conversations = rimu.mailbox_conversations(inbox.0, 0, 10).unwrap();
        assert_eq!(
            (conversations.len(), conversations[0].thread_count, conversations[0].mailbox_id),
            (1, 1, Some(inbox.0))
        );
        assert_eq!(rimu.smart_conversations(SmartMailbox::AllInboxes, 0, 10).unwrap().len(), 1);
        // Quick filters: the unread message passes "unread" and fails "starred", in every kind of list.
        let unread = ListFilter { unread: true, ..ListFilter::default() };
        let starred = ListFilter { starred: true, ..ListFilter::default() };
        assert_eq!(rimu.mailbox_conversations_filtered(inbox.0, unread, vec![], 0, 10).unwrap(), conversations);
        assert!(rimu.mailbox_conversations_filtered(inbox.0, starred, vec![], 0, 10).unwrap().is_empty());
        let kept = vec![conversations[0].thread_id];
        assert_eq!(rimu.mailbox_conversations_filtered(inbox.0, starred, kept, 0, 10).unwrap(), conversations);
        assert_eq!(rimu.mailboxes_conversations_filtered(vec![inbox.0], unread, vec![], 0, 10).unwrap().len(), 1);
        assert!(rimu.mailboxes_conversations_filtered(vec![inbox.0], starred, vec![], 0, 10).unwrap().is_empty());
        for kind in SMART_MAILBOXES {
            let plain = rimu.smart_conversations(kind, 0, 10).unwrap();
            assert_eq!(rimu.smart_conversations_filtered(kind, unread, vec![], 0, 10).unwrap(), plain, "{kind:?}");
            assert!(rimu.smart_conversations_filtered(kind, starred, vec![], 0, 10).unwrap().is_empty(), "{kind:?}");
        }
        assert_eq!(rimu.thread_messages(conversations[0].thread_id, None, None).unwrap()[0].subject, "Invoice");
        let rows = rimu.messages(inbox.0, 0, 10).unwrap();
        assert_eq!(
            (rows[0].subject.as_str(), rows[0].is_read, rows[0].from_name.as_deref()),
            ("Invoice", false, Some("Anna"))
        );
        let found = rimu.search("invoce".into(), 0, 10).unwrap();
        assert_eq!(found.total, 1);
        assert_eq!((found.rows[0].mailbox_id, rows[0].mailbox_id), (Some(inbox.0), Some(inbox.0)));
        let details = rimu.message_details(rows[0].id).unwrap();
        assert_eq!((details.from[0].email.as_str(), details.mailbox_id), ("anna@example.com", Some(inbox.0)));
        assert_eq!(rimu.attachment(rows[0].id, 0).unwrap(), None);
        let suggested = rimu.suggest_recipients("ann".into(), 5).unwrap();
        assert_eq!((suggested.len(), suggested[0].email.as_str()), (1, "anna@example.com"));
        let anna = rimu.contact_details("Anna@example.com".into()).unwrap().unwrap();
        assert_eq!((anna.name.as_deref(), anna.received, anna.sent), (Some("Anna"), 1, 0));
        assert_eq!(anna.last_message, rows[0].date);
        assert_eq!(rimu.contact_details("nobody@example.com".into()).unwrap(), None);
        let reply = rimu.reply_draft(rows[0].id, false).unwrap();
        assert_eq!(
            (reply.to, reply.subject.as_str(), reply.in_reply_to),
            (vec!["anna@example.com".to_string()], "Re: Invoice", Some(rows[0].id))
        );
        assert!(rimu.preview_markdown("*x*".into()).contains("<em>x</em>"));
        assert!(found.rows[0].snippet.iter().any(|part| part.highlighted) || !found.rows[0].subject.is_empty());
        assert!(rimu.render_message(rows[0].id, false).unwrap().document.contains("Please pay."));
        assert_eq!(rimu.inline_image(rows[0].id, "nope".into()).unwrap(), None);

        let read = rimu.set_read(inbox.0, rows[0].id, true).unwrap().unwrap();
        assert!(rimu.messages(inbox.0, 0, 10).unwrap()[0].is_read);
        assert!(rimu.undo(read).unwrap());
        rimu.archive(inbox.0, rows[0].id).unwrap();
        assert!(rimu.messages(inbox.0, 0, 10).unwrap().is_empty());

        let draft = DraftInfo {
            account_id: account.0,
            from_address: None,
            to: vec!["bob@example.com".into()],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "Hi".into(),
            markdown: "Hello".into(),
            in_reply_to: None,
            forward_of: None,
            attachments: vec![DraftFile {
                filename: "a.txt".into(),
                mime: "text/plain".into(),
                data: b"hi".to_vec(),
                inline_cid: None,
                reduce_file_size: false,
                original: None,
            }],
            quoted: None,
            adds_signature: None,
            expected_sender: None,
            answers_encrypted: false,
            encrypt: false,
            may_hold_original: false,
        };
        let saved = rimu.save_draft(None, draft.clone()).unwrap();
        assert_eq!(rimu.save_draft(Some(saved), draft.clone()).unwrap(), saved);
        assert_eq!(rimu.drafts().unwrap()[0].subject, "Hi");
        assert_eq!(rimu.load_draft(saved).unwrap(), draft);
        let queued = rimu.send(draft.clone(), Some(saved), 5).unwrap();
        assert!(rimu.drafts().unwrap().is_empty(), "sending consumes the saved draft");
        assert_eq!(rimu.outbox(account.0).unwrap()[0].status, OutboxStatus::Queued);
        assert!(rimu.cancel_send(queued).unwrap());

        // The undo-send delay is the caller's: 30 seconds, or none at all.
        let before = unix_now();
        let slow = rimu.send(draft.clone(), None, 30).unwrap();
        let waits = rimu.outbox(account.0).unwrap()[0].not_before - before;
        assert!((30..=31).contains(&waits), "{waits}");
        assert!(rimu.cancel_send(slow).unwrap());
        rimu.send(draft, None, 0).unwrap();
        assert!(rimu.outbox(account.0).unwrap()[0].not_before <= unix_now(), "no delay: due at once");
    }

    /// The "reduce file size" choice of each attachment comes back with a
    /// saved draft, and a later save can change it.
    #[test]
    fn the_reduce_file_size_choice_of_an_attachment_is_saved_with_the_draft() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let account = rimu.core.store().add_account("me@example.com", "Me").unwrap();
        let file = |name: &str, reduce_file_size: bool| DraftFile {
            filename: name.into(),
            mime: "image/png".into(),
            data: name.as_bytes().to_vec(),
            inline_cid: None,
            reduce_file_size,
            original: None,
        };
        let mut draft = DraftInfo {
            account_id: account.0,
            from_address: None,
            to: vec!["bob@example.com".into()],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "Photos".into(),
            markdown: "See".into(),
            in_reply_to: None,
            forward_of: None,
            attachments: vec![file("a.png", true), file("b.png", false)],
            quoted: None,
            adds_signature: None,
            expected_sender: None,
            answers_encrypted: false,
            encrypt: false,
            may_hold_original: false,
        };
        let saved = rimu.save_draft(None, draft.clone()).unwrap();
        let flags = |draft: &DraftInfo| draft.attachments.iter().map(|f| f.reduce_file_size).collect::<Vec<_>>();
        assert_eq!(flags(&rimu.load_draft(saved).unwrap()), [true, false]);
        draft.attachments = vec![file("a.png", false), file("b.png", true)];
        rimu.save_draft(Some(saved), draft).unwrap();
        assert_eq!(flags(&rimu.load_draft(saved).unwrap()), [false, true]);
    }

    /// The port says how IMAP is encrypted unless the caller does, and the
    /// core always says it.
    #[test]
    fn an_account_keeps_how_its_imap_server_is_encrypted() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let cases = [
            (993, None, ImapSecurity::Tls),
            (143, None, ImapSecurity::StartTls),
            (1143, None, ImapSecurity::Tls),
            (1143, Some(ImapSecurity::StartTls), ImapSecurity::StartTls),
            (143, Some(ImapSecurity::Tls), ImapSecurity::Tls),
        ];
        for (imap_port, imap_security, expected) in cases {
            let servers = ServerInfo {
                imap_host: " imap.example.org ".into(),
                imap_port,
                smtp_host: "smtp.example.org".into(),
                smtp_port: 465,
                imap_security,
            };
            let email = "me@example.org".to_string();
            let id = rimu.add_account(email, String::new(), "Me".into(), servers, AuthMethod::Password).unwrap();
            let stored = rimu.account_servers(id).unwrap().unwrap();
            assert_eq!((stored.imap_host.as_str(), stored.imap_port), ("imap.example.org", imap_port));
            assert_eq!(stored.imap_security, Some(expected), "{imap_port} {imap_security:?}");
        }
        assert_eq!(google_servers().imap_security, Some(ImapSecurity::Tls));
    }

    #[test]
    fn accounts_are_added_with_guessed_servers_and_push_reports_failures() {
        struct Collect(std::sync::mpsc::Sender<CoreEvent>);
        impl CoreObserver for Collect {
            fn on_event(&self, event: CoreEvent) {
                let _ = self.0.send(event);
            }
        }
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let guess = guess_servers("me@gmail.com".into());
        assert_eq!((guess.imap_host.as_str(), guess.smtp_port), ("imap.gmail.com", 465));

        // A closed local port stands in for an unreachable server.
        let unreachable = ServerInfo {
            imap_host: "127.0.0.1".into(),
            imap_port: 1,
            smtp_host: "127.0.0.1".into(),
            smtp_port: 1,
            imap_security: None,
        };
        let id = rimu
            .add_account(
                " me@example.com ".into(),
                " login-name ".into(),
                "Me".into(),
                unreachable.clone(),
                AuthMethod::Password,
            )
            .unwrap();
        assert_eq!(rimu.accounts().unwrap()[0].email, "me@example.com");
        assert_eq!(rimu.accounts().unwrap()[0].username, "login-name", "the user name is kept, trimmed");
        assert!(rimu.accounts().unwrap()[0].can_sync);
        assert!(matches!(
            rimu.check_login(unreachable.clone(), "me@example.com".into(), "pw".into(), AuthMethod::Password),
            Err(RimuError::Network { .. })
        ));

        assert_eq!(rimu.accounts().unwrap()[0].auth, AuthMethod::Password);
        // Without a configured client, Google sign-in is unavailable and says so.
        if !rimu.google_sign_in_available() {
            let refused =
                rimu.check_login(unreachable.clone(), "me@example.com".into(), "refresh".into(), AuthMethod::Google);
            assert!(matches!(refused, Err(RimuError::Invalid { .. })), "{refused:?}");
        }
        // The same for Microsoft, in its own words.
        if !rimu.microsoft_sign_in_available() {
            let refused =
                rimu.check_login(unreachable, "me@outlook.com".into(), "refresh".into(), AuthMethod::Microsoft);
            assert!(
                matches!(&refused, Err(RimuError::Invalid { message }) if message.contains("Microsoft")),
                "{refused:?}"
            );
            struct NoBrowser;
            impl UrlOpener for NoBrowser {
                fn open_url(&self, _url: String) {
                    panic!("no page is opened without a client id");
                }
            }
            let refused = rimu.sign_in_with_microsoft("me@outlook.com".into(), Box::new(NoBrowser));
            assert!(matches!(refused, Err(RimuError::Invalid { .. })), "{refused:?}");
        }
        assert_eq!(rimu.rotated_secret("pw".into()), None, "a password is never replaced");
        let outlook = microsoft_servers();
        assert_eq!(
            (outlook.imap_host.as_str(), outlook.imap_port, outlook.smtp_host.as_str(), outlook.smtp_port),
            ("outlook.office365.com", 993, "smtp-mail.outlook.com", 587)
        );

        let (events, seen) = std::sync::mpsc::channel();
        rimu.set_observer(Some(Box::new(Collect(events))));
        rimu.start_push(id, "pw".into()).unwrap();
        let event = seen.recv_timeout(Duration::from_secs(10)).unwrap();
        assert!(matches!(event, CoreEvent::PushConnecting { account_id } if account_id == id), "{event:?}");
        let event = seen.recv_timeout(Duration::from_secs(10)).unwrap();
        assert!(
            matches!(event, CoreEvent::PushDisconnected { account_id, retry_in: 5, .. } if account_id == id),
            "{event:?}"
        );
        // Asked to check now, the waiting connection tries again at once and says so.
        let asked = std::time::Instant::now();
        assert!(rimu.refresh_push(id));
        let event = seen.recv_timeout(Duration::from_secs(10)).unwrap();
        assert!(matches!(event, CoreEvent::PushConnecting { account_id } if account_id == id), "{event:?}");
        let event = seen.recv_timeout(Duration::from_secs(10)).unwrap();
        assert!(
            matches!(event, CoreEvent::PushDisconnected { account_id, retry_in: 5, .. } if account_id == id),
            "{event:?}"
        );
        assert!(asked.elapsed() < Duration::from_secs(3), "retried only after {:?}", asked.elapsed());
        rimu.stop_push(id);
        rimu.stop_push(id);
        assert!(!rimu.refresh_push(id), "nothing runs after the stop");
        assert!(matches!(rimu.start_push(999, "pw".into()), Err(RimuError::NotFound { .. })));
    }

    /// Switching a Google sign-in account to an app password is `add_account`
    /// again with the password method: the account keeps its id, servers,
    /// mailboxes, sync cursors, mail and search index; only `auth` changes.
    #[test]
    fn changing_the_sign_in_method_keeps_the_account_and_its_mail() {
        use rimu_store::SyncCursor;

        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let gmail = google_servers();
        let id = rimu
            .add_account("me@gmail.com".into(), "me@gmail.com".into(), "Me".into(), gmail.clone(), AuthMethod::Google)
            .unwrap();
        let other = rimu
            .add_account("else@example.org".into(), String::new(), "Else".into(), gmail.clone(), AuthMethod::Google)
            .unwrap();
        let store = rimu.core.store();
        let inbox = store.upsert_mailbox(AccountId(id), "INBOX", Some(MailboxRole::Inbox)).unwrap();
        store.upsert_mailbox(AccountId(id), "Work/Receipts", None).unwrap();
        let cursor = SyncCursor { uidvalidity: Some(7), uidnext: Some(42), highestmodseq: Some(9001) };
        store.set_sync_cursor(inbox, cursor).unwrap();
        let raw = b"Message-ID: <1@x>\r\nFrom: Anna <anna@example.com>\r\nSubject: Invoice\r\n\r\nPlease pay.\r\n";
        rimu.core
            .ingest(&Location { mailbox: inbox, uid: 41, flags: Flags::default(), modseq: Some(9001) }, raw)
            .unwrap();
        while rimu.core.index_pending(10).unwrap() > 0 {}

        let mailboxes_before = store.mailboxes(AccountId(id)).unwrap();
        let rows_before = rimu.messages(inbox.0, 0, 10).unwrap();
        let counts_before = store.message_counts().unwrap();
        assert_eq!(rimu.accounts().unwrap()[0].auth, AuthMethod::Google);
        assert_eq!((rows_before.len(), rimu.search("invoice".into(), 0, 10).unwrap().total), (1, 1));

        let again = rimu
            .add_account("me@gmail.com".into(), "me@gmail.com".into(), "Me".into(), gmail.clone(), AuthMethod::Password)
            .unwrap();

        assert_eq!(again, id, "the same account, not a new one");
        let accounts = rimu.accounts().unwrap();
        assert_eq!(accounts.len(), 2);
        assert_eq!(
            (accounts[0].id, accounts[0].auth, accounts[0].email.as_str()),
            (id, AuthMethod::Password, "me@gmail.com")
        );
        assert!(accounts[0].uses_labels, "still a Gmail account");
        assert_eq!((accounts[1].id, accounts[1].auth), (other, AuthMethod::Google), "other accounts are untouched");
        assert_eq!(rimu.account_servers(id).unwrap(), Some(gmail));
        let mailboxes_after = store.mailboxes(AccountId(id)).unwrap();
        assert_eq!(mailboxes_after.len(), 2);
        for (before, after) in mailboxes_before.iter().zip(&mailboxes_after) {
            assert_eq!((before.id, &before.name, before.role), (after.id, &after.name, after.role));
            assert_eq!(
                (before.uidvalidity, before.uidnext, before.highestmodseq),
                (after.uidvalidity, after.uidnext, after.highestmodseq),
                "sync cursors are kept, so nothing is downloaded again"
            );
        }
        let kept = store.mailbox(inbox).unwrap();
        assert_eq!((kept.uidvalidity, kept.uidnext, kept.highestmodseq), (Some(7), Some(42), Some(9001)));
        let rows_after = rimu.messages(inbox.0, 0, 10).unwrap();
        assert_eq!(
            (rows_after.len(), rows_after[0].id, rows_after[0].subject.as_str()),
            (1, rows_before[0].id, "Invoice")
        );
        assert_eq!(store.message_counts().unwrap(), counts_before);
        assert_eq!(rimu.search("invoice".into(), 0, 10).unwrap().total, 1, "the search index still finds it");
    }

    #[test]
    fn errors_are_grouped_for_the_ui() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        assert!(matches!(rimu.render_message(99, false), Err(RimuError::NotFound { .. })));
        assert!(matches!(rimu.sync(99, "x".into()), Err(RimuError::NotFound { .. })));
        assert!(matches!(rimu.archive(1, 1), Err(RimuError::NotFound { .. })));
    }
}
