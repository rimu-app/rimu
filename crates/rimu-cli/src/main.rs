//! `rimu`: a headless front end to the Rimu core, for development.
//!
//! ```text
//! rimu account add me@example.com --host imap.example.com
//! rimu sync
//! rimu search 'from:anna invoce is:unread'
//! ```

mod files;
mod folders;
mod model;
mod paths;
mod secrets;

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use anyhow::{bail, Context};
use clap::{Parser, Subcommand};
use rimu_core::{Core, Draft, OutgoingAttachment};
use rimu_model::Address;
use rimu_store::{Account, AuthKind, DraftContent, DraftId, Flags, ImapSecurity, MailKind, MailboxRole};
use rimu_sync::{
    connect_smtp_with, connect_tls, find_servers, login_with, send_due, sync_account, sync_account_with, watch_mailbox,
    Credential, CredentialSource, FoundServers, ImapServer, OAuthClient, OAuthCredentials, OAuthProvider,
    ServersSource, SmtpServer, SyncProgress, SyncReport,
};
use tracing_subscriber::filter::{filter_fn, Directive, EnvFilter, FilterExt};
use tracing_subscriber::fmt::MakeWriter;
use tracing_subscriber::layer::{Layer, SubscriberExt};
use tracing_subscriber::registry::LookupSpan;
use tracing_subscriber::util::SubscriberInitExt;

/// Crates whose debug and trace logs carry raw protocol data: IMAP commands
/// with the `LOGIN` password and fetched message bodies (`async_imap`, which
/// parses with `imap_proto`), and HTTP requests byte for byte, OAuth token
/// requests included (`ureq_proto`). They log at `warn` at most.
const WIRE_LOG_TARGETS: [&str; 3] = ["async_imap", "imap_proto", "ureq_proto"];

/// Directory of downloaded embedding models inside the data directory.
const MODELS_DIR: &str = "models";
/// How long one embedding slice runs before progress is printed.
const EMBED_SLICE: Duration = Duration::from_secs(20);
/// Messages indexed per batch after a sync.
const INDEX_BATCH: usize = 500;

/// Command-line arguments.
#[derive(Debug, Parser)]
#[command(name = "rimu", version, about = "Headless Rimu mail client (development tool)")]
struct Cli {
    /// Data directory (default: the platform's application data folder).
    #[arg(long, env = "RIMU_DATA", global = true)]
    data: Option<PathBuf>,
    /// Switch on semantic search. The first use downloads the embedding
    /// model (multilingual-e5-small, 487 MB) into the data directory from
    /// addresses pinned to one commit, checking every file's hash.
    #[arg(long, env = "RIMU_SEMANTIC", global = true)]
    semantic: bool,
    /// What to do.
    #[command(subcommand)]
    command: Command,
}

/// Top-level commands.
#[derive(Debug, Subcommand)]
enum Command {
    /// Manage accounts.
    #[command(subcommand)]
    Account(AccountCommand),
    /// Sync every account: download its mail and index it, and send what waits.
    ///
    /// What waits in the data directory goes to the servers: mail queued in
    /// the outbox is sent to its recipients, and queued changes (flags,
    /// moves, labels), copies of sent mail, drafts and what mail rules do
    /// change the mailbox. In a new data directory nothing waits.
    Sync,
    /// Sync (which also sends what waits, see `rimu sync --help`), then stay connected and fetch new inbox mail as it arrives
    /// (IMAP IDLE) until Ctrl-C. Watches the first account, or the one named.
    Watch {
        /// E-mail address of the account to watch.
        #[arg(long)]
        account: Option<String>,
    },
    /// Mark a message read, unread, starred or unstarred. Sent on the next sync.
    Mark {
        /// What to set.
        #[arg(value_enum)]
        what: MarkKind,
        /// Message id, as printed by `rimu search`.
        id: u64,
        /// Folder the message is in: a role or a name (or part of one) in
        /// the message's account.
        #[arg(long = "in", default_value = "inbox")]
        mailbox: String,
    },
    /// Move a message: `archive`, `trash`, `junk`, `inbox`, or a mailbox name.
    /// Sent on the next sync.
    Move {
        /// Message id, as printed by `rimu search`.
        id: u64,
        /// Destination: a role or a name (or part of one) in the message's
        /// account.
        to: String,
        /// Folder the message is in: a role or a name (or part of one) in
        /// the message's account.
        #[arg(long = "in", default_value = "inbox")]
        mailbox: String,
    },
    /// Queue a message for sending; `rimu sync` delivers it. The body is
    /// Markdown, read from --body or from standard input.
    Send {
        /// Recipient address (repeatable).
        #[arg(long, required = true)]
        to: Vec<String>,
        /// Cc address (repeatable).
        #[arg(long)]
        cc: Vec<String>,
        /// Subject.
        #[arg(long)]
        subject: String,
        /// Body in Markdown; read from standard input when omitted.
        #[arg(long)]
        body: Option<String>,
        /// Id of the message this replies to, as printed by `rimu search`.
        #[arg(long)]
        reply_to: Option<u64>,
        /// File to attach (repeatable).
        #[arg(long)]
        attach: Vec<PathBuf>,
        /// Image to show inside the text (repeatable); refer to it in the
        /// body as `![alt](cid:<file name>)`.
        #[arg(long)]
        inline: Vec<PathBuf>,
        /// Do not append the account's signature.
        #[arg(long)]
        no_signature: bool,
        /// E-mail address of the sending account (default: the first account).
        #[arg(long)]
        account: Option<String>,
    },
    /// Show mail waiting in the outbox.
    Outbox,
    /// Save a draft; `rimu sync` mirrors it to the server's Drafts mailbox.
    Draft {
        /// Recipient address (repeatable).
        #[arg(long)]
        to: Vec<String>,
        /// Subject.
        #[arg(long, default_value = "")]
        subject: String,
        /// Body in Markdown.
        #[arg(long, default_value = "")]
        body: String,
        /// Discard the saved draft with this id instead of saving one.
        #[arg(long)]
        discard: Option<i64>,
    },
    /// Embed indexed mail for semantic search, newest first (needs --semantic).
    Embed,
    /// Search local mail.
    Search {
        /// The query, e.g. 'from:anna invoce in:inbox'.
        query: String,
        /// Maximum number of results.
        #[arg(long, default_value_t = 20)]
        limit: usize,
    },
}

/// What `rimu mark` sets.
#[derive(Debug, Clone, Copy, clap::ValueEnum)]
enum MarkKind {
    /// Mark as read.
    Read,
    /// Mark as unread.
    Unread,
    /// Add a star.
    Star,
    /// Remove the star.
    Unstar,
}

/// Account commands.
#[derive(Debug, Subcommand)]
enum AccountCommand {
    /// Add an account, or change its server. Prompts for the password and
    /// saves it in the system keychain.
    Add {
        /// E-mail address; also the IMAP user name.
        email: String,
        /// IMAP server host.
        #[arg(long)]
        host: String,
        /// IMAP server port: 993 for implicit TLS, 143 for STARTTLS.
        #[arg(long, default_value_t = 993)]
        port: u16,
        /// Use STARTTLS on an IMAP port other than 143.
        #[arg(long)]
        starttls: bool,
        /// Name to show for the account.
        #[arg(long, default_value = "")]
        name: String,
        /// SMTP server host for sending (default: the IMAP host with `imap.`
        /// replaced by `smtp.`).
        #[arg(long)]
        smtp_host: Option<String>,
        /// SMTP server port: 465 for implicit TLS, 587 for STARTTLS.
        #[arg(long, default_value_t = 465)]
        smtp_port: u16,
        /// Sign in with Google in the browser instead of typing a password.
        #[arg(long)]
        google: bool,
        /// Sign in with Microsoft (Outlook.com or Microsoft 365) in the
        /// browser instead of typing a password.
        #[arg(long, conflicts_with = "google")]
        microsoft: bool,
        /// Development only: keep the password in a private file under the
        /// data directory instead of the system keychain. Use it where the
        /// keychain cannot prompt, such as a remote shell.
        #[arg(long)]
        password_file: bool,
    },
    /// List accounts.
    List,
    /// Look up the servers for an address, without adding it or signing in.
    /// Sends only the domain, not the address.
    Servers {
        /// E-mail address.
        email: String,
    },
    /// Set an account's signature (Markdown; empty text removes it).
    Signature {
        /// E-mail address of the account.
        email: String,
        /// The signature text.
        text: String,
    },
}

/// The log filter for a `RIMU_LOG` value.
///
/// Input: the value, `None` when unset. Returns the filter it describes
/// (`warn` when unset or invalid) with [`WIRE_LOG_TARGETS`] pinned to `warn`,
/// replacing whatever the value says for those exact targets.
fn env_filter(spec: Option<&str>) -> EnvFilter {
    let mut filter = EnvFilter::try_new(spec.unwrap_or("warn")).unwrap_or_else(|_| EnvFilter::new("warn"));
    for target in WIRE_LOG_TARGETS {
        filter = filter.add_directive(format!("{target}=warn").parse::<Directive>().expect("a valid directive"));
    }
    filter
}

/// Whether a log target belongs to one of the [`WIRE_LOG_TARGETS`] crates.
///
/// Input: the target, a module path such as `async_imap::imap_stream`.
/// Returns true for the crate itself and any of its modules.
fn is_wire_target(target: &str) -> bool {
    WIRE_LOG_TARGETS
        .iter()
        .any(|name| target.strip_prefix(name).is_some_and(|rest| rest.is_empty() || rest.starts_with("::")))
}

/// The layer that writes logs as text.
///
/// Inputs: the `RIMU_LOG` value (`None` when unset) and where to write.
/// Returns a layer filtered by [`env_filter`] and, whatever the value asks
/// for, also by a check that drops every event and span below `warn` from
/// the [`WIRE_LOG_TARGETS`] crates, so no directive (a more specific target,
/// a span filter) can bring their wire logs back.
fn log_layer<S, W>(spec: Option<&str>, writer: W) -> impl Layer<S>
where
    S: tracing::Subscriber + for<'span> LookupSpan<'span>,
    W: for<'w> MakeWriter<'w> + Send + Sync + 'static,
{
    let quiet_wire = filter_fn(|meta| !(is_wire_target(meta.target()) && *meta.level() > tracing::Level::WARN));
    tracing_subscriber::fmt::layer().with_writer(writer).with_filter(env_filter(spec).and(quiet_wire))
}

/// Parse arguments, run the command and report errors.
fn main() -> anyhow::Result<()> {
    tracing_subscriber::registry().with(log_layer(std::env::var("RIMU_LOG").ok().as_deref(), std::io::stderr)).init();
    let cli = Cli::parse();
    let dir = paths::data_dir(cli.data)?;
    let dir = dir.as_path();
    let core = if cli.semantic {
        let embedder = model::load_embedder(&dir.join(MODELS_DIR)).context("could not load the embedding model")?;
        Core::open_with_embedder(dir, Box::new(embedder))
    } else {
        Core::open(dir)
    }
    .with_context(|| format!("could not open the data directory {}", dir.display()))?;
    if !core.store().withheld_messages(1)?.is_empty() {
        // Nothing looks at the rest of the mail in the background here.
        core.look_through_stored_mail(std::time::Duration::ZERO)?;
    }
    match cli.command {
        Command::Account(AccountCommand::Add {
            email,
            host,
            port,
            starttls,
            name,
            smtp_host,
            smtp_port,
            google,
            microsoft,
            password_file,
        }) => {
            let smtp_host = smtp_host.unwrap_or_else(|| default_smtp_host(&host));
            let auth = match (google, microsoft) {
                (true, _) => AuthKind::Google,
                (false, true) => AuthKind::Microsoft,
                (false, false) => AuthKind::Password,
            };
            let security = if starttls { ImapSecurity::StartTls } else { ImapSecurity::for_port(port) };
            add_account(
                &core,
                dir,
                &NewAccount { email, host, port, security, name, smtp_host, smtp_port, auth, password_file },
            )
        }
        Command::Account(AccountCommand::List) => list_accounts(&core),
        Command::Account(AccountCommand::Servers { email }) => {
            let runtime = tokio::runtime::Builder::new_multi_thread().enable_all().build()?;
            print!("{}", describe_servers(&runtime.block_on(find_servers(&email))));
            Ok(())
        }
        Command::Sync => tokio::runtime::Builder::new_multi_thread().enable_all().build()?.block_on(sync(&core, dir)),
        Command::Watch { account } => tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()?
            .block_on(watch(&core, dir, account.as_deref())),
        Command::Send { to, cc, subject, body, reply_to, attach, inline, no_signature, account } => {
            let mut attachments = Vec::new();
            for path in &attach {
                attachments.push(files::read_attachment(path, false)?);
            }
            for path in &inline {
                attachments.push(files::read_attachment(path, true)?);
            }
            let mail = NewMail { to, cc, subject, body, reply_to, attachments, signature: !no_signature };
            queue_mail(&core, account.as_deref(), mail)
        }
        Command::Account(AccountCommand::Signature { email, text }) => {
            let account = pick_account(&core, Some(&email))?;
            core.store().set_signature(account.id, &text)?;
            println!("Signature saved for {email}.");
            Ok(())
        }
        Command::Outbox => show_outbox(&core),
        Command::Draft { to, subject, body, discard } => draft(&core, to, subject, body, discard),
        Command::Embed => embed(&core),
        Command::Mark { what, id, mailbox } => mark(&core, what, id, &mailbox),
        Command::Move { id, to, mailbox } => move_message(&core, id, &to, &mailbox),
        Command::Search { query, limit } => search(&core, &query, limit),
    }
}

/// What `rimu account add` was asked to do.
#[derive(Debug)]
struct NewAccount {
    /// E-mail address; also the IMAP user name.
    email: String,
    /// IMAP server host.
    host: String,
    /// IMAP server port.
    port: u16,
    /// How the connection to the IMAP server is encrypted.
    security: ImapSecurity,
    /// Display name.
    name: String,
    /// SMTP server host.
    smtp_host: String,
    /// SMTP server port.
    smtp_port: u16,
    /// How the account signs in: a typed password, or Google or Microsoft in the browser.
    auth: AuthKind,
    /// Keep the secret in a private file instead of the keychain.
    password_file: bool,
}

/// Guess the SMTP host from the IMAP host.
///
/// Input: the IMAP host. Returns it with a leading `imap.` replaced by
/// `smtp.`, which is right for Gmail, Fastmail and most providers.
fn default_smtp_host(imap_host: &str) -> String {
    match imap_host.strip_prefix("imap.") {
        Some(rest) => format!("smtp.{rest}"),
        None => imap_host.to_string(),
    }
}

/// Add or update an account and store its password.
///
/// Inputs: the core, the data directory and the account details. The password
/// is read from the terminal without echo and saved in the keychain, or in a
/// private file when asked. Returns an error if the prompt, the secret store
/// or the store fails.
fn add_account(core: &Core, data_dir: &Path, new: &NewAccount) -> anyhow::Result<()> {
    let email = new.email.as_str();
    let password: String = match new.auth {
        AuthKind::Google => google_refresh_token(data_dir, email)?,
        AuthKind::Microsoft => microsoft_refresh_token(data_dir, email)?,
        AuthKind::Password => {
            let password = rpassword::prompt_password(format!("Password (or app password) for {email}: "))?;
            if password.trim().is_empty() {
                bail!("no password entered");
            }
            // App passwords are often shown in groups; the spaces are not part of them.
            if rimu_store::is_gmail_host(&new.host) {
                password.split_whitespace().collect()
            } else {
                password
            }
        }
    };
    let place = if new.password_file {
        format!("the private file {}", secrets::store_password_file(data_dir, email, &password)?.display())
    } else {
        secrets::store_password(email, &password)?;
        "the system keychain".to_string()
    };
    let account = core.store().add_account(email, &new.name)?;
    core.store().set_secured_imap_server(account, &new.host, new.port, new.security)?;
    core.store().set_account_auth(account, new.auth)?;
    core.store().set_smtp_server(account, &new.smtp_host, new.smtp_port)?;
    let what = match new.auth {
        AuthKind::Google => "Google sign-in token",
        AuthKind::Microsoft => "Microsoft sign-in token",
        AuthKind::Password => "password",
    };
    println!("Saved {email} ({}:{}). The {what} is in {place}.", new.host, new.port);
    Ok(())
}

/// Sign in with Google in the browser and return the refresh token.
///
/// Inputs: the data directory (where the Google client may be configured)
/// and the address to pre-fill. Opens the default browser and waits for the
/// sign-in to finish. Returns the refresh token, never printed.
fn google_refresh_token(data_dir: &Path, email: &str) -> anyhow::Result<String> {
    let client = OAuthClient::google(data_dir).context(
        "Google sign-in is not set up: put the client JSON from Google's console at google-oauth-client.json in the data directory",
    )?;
    browser_refresh_token(&OAuthProvider::google(), &client, email, "Google")
}

/// Sign in with Microsoft in the browser and return the refresh token.
///
/// Inputs: the data directory (where the Microsoft client id may be
/// configured) and the address to pre-fill. Opens the default browser and
/// waits for the sign-in to finish. Returns the refresh token, never printed.
fn microsoft_refresh_token(data_dir: &Path, email: &str) -> anyhow::Result<String> {
    let client = OAuthClient::microsoft(data_dir).context(
        "Microsoft sign-in is not set up: put {\"client_id\": \"…\"} at microsoft-oauth-client.json in the data directory",
    )?;
    browser_refresh_token(&OAuthProvider::microsoft(), &client, email, "Microsoft")
}

/// Run a browser sign-in and return the refresh token.
///
/// Inputs: the provider, its client, the address to pre-fill and the
/// provider's name for the messages. Opens the default browser and waits
/// for the sign-in to finish. Returns the refresh token, never printed.
fn browser_refresh_token(
    provider: &OAuthProvider,
    client: &OAuthClient,
    email: &str,
    name: &str,
) -> anyhow::Result<String> {
    let runtime = tokio::runtime::Builder::new_multi_thread().enable_all().build()?;
    let open = |url: &str| {
        println!("Opening your browser to sign in with {name}…");
        if std::process::Command::new("open").arg(url).status().map_or(true, |status| !status.success()) {
            println!("Could not open the browser. Open this address yourself:\n{url}");
        }
    };
    let tokens = runtime.block_on(rimu_sync::sign_in(provider, client, email, open))?;
    Ok(tokens.refresh_token)
}

/// The credential to log in with now, from an account's stored secret.
///
/// Inputs: the data directory, the account and its secret (a password, or a
/// Google or Microsoft refresh token, which is traded for an access token
/// here). Returns the credential, or an error when the provider's sign-in is
/// not set up or the token is no longer accepted. A refresh token Microsoft
/// replaces meanwhile is not saved: the stored one keeps working for its
/// lifetime (90 days), and the app, which does save it, is the place for an
/// account in daily use.
fn credential_for(data_dir: &Path, account: &Account, secret: String) -> anyhow::Result<Credential> {
    match account.auth {
        AuthKind::Password => Ok(Credential::Password(secret)),
        AuthKind::Google => {
            let client = OAuthClient::google(data_dir).context("Google sign-in is not set up on this machine")?;
            let source = OAuthCredentials::new(OAuthProvider::google(), client, secret);
            Ok(tokio::task::block_in_place(|| source.credential())?)
        }
        AuthKind::Microsoft => {
            let client = OAuthClient::microsoft(data_dir).context("Microsoft sign-in is not set up on this machine")?;
            let source = OAuthCredentials::new(OAuthProvider::microsoft(), client, secret);
            Ok(tokio::task::block_in_place(|| source.credential())?)
        }
    }
}

/// Print the configured accounts.
///
/// Input: the core. Returns an error if the store fails.
fn list_accounts(core: &Core) -> anyhow::Result<()> {
    for account in core.store().accounts()? {
        match &account.imap {
            Some((host, port)) => match account.imap_security {
                ImapSecurity::Tls => println!("{}  {host}:{port}", account.email),
                ImapSecurity::StartTls => println!("{}  {host}:{port} (STARTTLS)", account.email),
            },
            None => println!("{}  (no server configured)", account.email),
        }
    }
    Ok(())
}

/// Describe the servers found for an address.
///
/// Input: what was found. Returns lines with the servers, how each is
/// encrypted, the user name when it is not the address, and the source.
fn describe_servers(found: &FoundServers) -> String {
    let (imap, smtp) = (&found.servers.imap, &found.servers.smtp);
    let imap_security = match imap.security {
        ImapSecurity::Tls => "TLS",
        ImapSecurity::StartTls => "STARTTLS",
    };
    let smtp_security = if smtp.starts_with_tls() { "TLS" } else { "STARTTLS" };
    let source = match found.source {
        ServersSource::KnownProvider => "known provider",
        ServersSource::GoogleHosted => "mail hosted by Google",
        ServersSource::MicrosoftHosted => "mail hosted by Microsoft",
        ServersSource::MailDomain => "published by the domain",
        ServersSource::ProviderDatabase => "Mozilla's provider database",
        ServersSource::MailExchange => "Mozilla's provider database, by the mail exchange",
        ServersSource::ServiceRecords => "the domain's SRV records",
        ServersSource::Guess => "a guess, nothing was published",
    };
    let username = found.username.as_ref().map_or_else(String::new, |name| format!("User    {name}\n"));
    let outside = if found.outside_domain { "Note    the servers are outside the address's domain\n" } else { "" };
    format!(
        "IMAP    {}:{} ({imap_security})\nSMTP    {}:{} ({smtp_security})\n{username}Source  {source}\n{outside}",
        imap.host, imap.port, smtp.host, smtp.port
    )
}

/// Sync every configured account, then index what was downloaded.
///
/// Inputs: the core and the data directory. One account failing does not stop
/// the others. Returns an error if any account failed.
async fn sync(core: &Core, data_dir: &Path) -> anyhow::Result<()> {
    let mut failures = 0;
    for account in core.store().accounts()? {
        if let Err(e) = sync_one(core, data_dir, &account).await {
            eprintln!("{}: sync failed: {e:#}", account.email);
            failures += 1;
        }
    }
    let started = Instant::now();
    let indexed = index_all(core)?;
    if indexed > 0 {
        println!("Indexed {indexed} messages in {:.1?}.", started.elapsed());
    }
    if failures > 0 {
        bail!("{failures} account(s) failed to sync");
    }
    Ok(())
}

/// Index everything that is waiting for the keyword index.
///
/// Input: the core. Messages an earlier version stored with garbled text
/// are corrected first (see [`Core::repair_garbled_text_step`]), so they
/// are indexed by what they say. Returns the number of messages indexed.
fn index_all(core: &Core) -> anyhow::Result<usize> {
    while tokio::task::block_in_place(|| core.repair_garbled_text_step(INDEX_BATCH))?.checked > 0 {}
    let mut indexed = 0;
    loop {
        let n = tokio::task::block_in_place(|| core.index_pending(INDEX_BATCH))?;
        if n == 0 {
            return Ok(indexed);
        }
        indexed += n;
    }
}

/// Sync one account fully, then watch its inbox until Ctrl-C.
///
/// Inputs: the core, the data directory and the e-mail address of the account
/// to watch (the first account when `None`). Returns an error when the
/// account is unknown or the connection fails.
async fn watch(core: &Core, data_dir: &Path, email: Option<&str>) -> anyhow::Result<()> {
    let accounts = core.store().accounts()?;
    let account = match email {
        Some(email) => {
            accounts.into_iter().find(|a| a.email == email).with_context(|| format!("no account {email}"))?
        }
        None => accounts.into_iter().next().context("no accounts; run `rimu account add` first")?,
    };
    let server = ImapServer::of(&account)?;
    let credential = credential_for(data_dir, &account, secrets::load_password(data_dir, &account.email)?)?;
    // Mail that cannot be sent must not keep the mailbox from being watched.
    if let Err(e) = send_outbox(core, &account, &credential).await {
        eprintln!("{}: could not send the waiting mail: {e:#}", account.email);
    }
    let connection = connect_tls(&server).await?;
    let mut session = login_with(connection, account.login_name(), &credential).await?;
    let report = sync_account(core, account.id, &mut session).await?;
    index_all(core)?;
    println!("{}: synced ({} downloaded). Watching INBOX; press Ctrl-C to stop.", account.email, report.downloaded);

    let stop = tokio::sync::Notify::new();
    let on_sync = |report: &SyncReport| {
        if report.downloaded + report.kept + report.flag_changes + report.removed_copies == 0 {
            return;
        }
        match index_all(core) {
            Ok(_) => println!(
                "INBOX: {} new, {} flag changes, {} removed",
                report.downloaded, report.flag_changes, report.removed_copies
            ),
            Err(e) => eprintln!("indexing failed: {e:#}"),
        }
    };
    // Nothing asks the CLI to check early; the signal is never raised.
    let refresh = tokio::sync::Notify::new();
    let watching = watch_mailbox(core, account.id, "INBOX", session, on_sync, &refresh, &stop);
    let interrupt = async {
        // If Ctrl-C cannot be observed, keep watching until the process is killed.
        if tokio::signal::ctrl_c().await.is_ok() {
            stop.notify_one();
        }
    };
    let (session, ()) = tokio::join!(watching, interrupt);
    // A failed LOGOUT loses nothing: everything is already stored.
    let _ = session?.logout().await;
    Ok(())
}

/// Sync one account.
///
/// Inputs: the core, the data directory and the account. Returns an error
/// when the account has no server or password, or when the connection or the
/// sync fails. Waiting mail that could not be sent does not stop the sync:
/// that error is returned after the sync has finished.
async fn sync_one(core: &Core, data_dir: &Path, account: &Account) -> anyhow::Result<()> {
    let server = ImapServer::of(account)?;
    let credential = credential_for(data_dir, account, secrets::load_password(data_dir, &account.email)?)?;
    let started = Instant::now();
    // Outgoing mail first: it is what the user is waiting for. A failure
    // to send is reported at the end, so it does not stop the sync itself.
    let sent = send_outbox(core, account, &credential).await;
    let connection = connect_tls(&server).await?;
    let mut session = login_with(connection, account.login_name(), &credential).await?;
    let show = std::io::IsTerminal::is_terminal(&std::io::stderr());
    let on_progress = |p: &SyncProgress| {
        if show && p.total > 0 {
            eprint!("\r{}: {} / {} messages ({})\x1b[K", account.email, p.done, p.total, p.mailbox);
        }
    };
    let report = sync_account_with(core, account.id, &mut session, &on_progress).await?;
    if show {
        eprint!("\r\x1b[K");
    }
    // A failed LOGOUT loses nothing: the sync is already stored.
    let _ = session.logout().await;
    println!(
        "{}: {} actions sent ({} refused), {} drafts uploaded, {} drafts removed, {} mailboxes ({} refused), {} downloaded ({} new), {} linked, {} flag changes, {} removed, {} deleted, {} mailboxes retired, {} unparseable, in {:.1?}",
        account.email,
        report.actions_applied,
        report.actions_rejected,
        report.drafts_uploaded,
        report.drafts_removed,
        report.mailboxes,
        report.mailboxes_refused,
        report.downloaded,
        report.new_messages,
        report.linked,
        report.flag_changes,
        report.removed_copies,
        report.deleted_messages,
        report.mailboxes_retired,
        report.unparseable,
        started.elapsed()
    );
    sent.context("the sync finished, but the waiting mail could not be sent")
}

/// Embed everything that has no vectors yet, printing progress.
///
/// Input: the core. Runs in slices until nothing is left. Returns an error
/// if embedding fails; does nothing when semantic search is off.
fn embed(core: &Core) -> anyhow::Result<()> {
    let started = Instant::now();
    let mut total = 0;
    loop {
        let done = core.embed_pending(Some(Instant::now() + EMBED_SLICE))?;
        if done == 0 {
            break;
        }
        total += done;
        println!("Embedded {total} messages ({:.0?})", started.elapsed());
    }
    if total == 0 {
        println!("Nothing to embed (is --semantic on?).");
    }
    Ok(())
}

/// Pick an account by address, or the first one.
///
/// Inputs: the core and the e-mail address, if given. Returns the account or
/// an error when there is none.
fn pick_account(core: &Core, email: Option<&str>) -> anyhow::Result<Account> {
    let accounts = core.store().accounts()?;
    match email {
        Some(email) => accounts.into_iter().find(|a| a.email == email).with_context(|| format!("no account {email}")),
        None => accounts.into_iter().next().context("no accounts; run `rimu account add` first"),
    }
}

/// What `rimu send` was asked to send.
#[derive(Debug)]
struct NewMail {
    /// To addresses.
    to: Vec<String>,
    /// Cc addresses.
    cc: Vec<String>,
    /// Subject.
    subject: String,
    /// Markdown body; read from standard input when `None`.
    body: Option<String>,
    /// Id of the message replied to.
    reply_to: Option<u64>,
    /// Files to send along.
    attachments: Vec<OutgoingAttachment>,
    /// Whether to append the account's signature.
    signature: bool,
}

/// Put a message in the outbox.
///
/// Inputs: the core, the sending account's address (first account when
/// `None`) and the message. The account's signature, if it has one and the
/// account signs this kind of mail (new mail, or a reply with `reply_to`),
/// is appended after the conventional `-- ` line. Returns an error if the
/// account is unknown or the draft has no recipients.
fn queue_mail(core: &Core, account: Option<&str>, mail: NewMail) -> anyhow::Result<()> {
    let account = pick_account(core, account)?;
    let mut markdown = match mail.body {
        Some(body) => body,
        None => std::io::read_to_string(std::io::stdin()).context("could not read the body from standard input")?,
    };
    let kind = if mail.reply_to.is_some() { MailKind::Reply } else { MailKind::New };
    if mail.signature && account.signature_options.signs(kind) && !account.signature.is_empty() {
        markdown = format!("{}\n\n-- \n{}", markdown.trim_end(), account.signature);
    }
    let addresses =
        |list: &[String]| list.iter().map(|email| Address { name: None, email: Some(email.clone()) }).collect();
    let draft = Draft {
        account: account.id,
        from: None,
        to: addresses(&mail.to),
        cc: addresses(&mail.cc),
        bcc: Vec::new(),
        subject: mail.subject,
        markdown,
        in_reply_to: mail.reply_to,
        forward_of: None,
        quoted: None,
        attachments: mail.attachments,
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    // This tool reads none of the user's certificates or keys, so it
    // cannot tell whether mail of an account that signs is to be signed:
    // the core refuses to queue it rather than let it go unsigned.
    match core.send(&draft, Duration::ZERO) {
        Ok(_) => {}
        Err(rimu_core::CoreError::SigningUnavailable(_)) => {
            bail!("{} signs its mail, which this tool cannot do; nothing was queued. Send it from Rimu.", account.email)
        }
        Err(e) => return Err(e.into()),
    }
    println!("Queued for {}; `rimu sync` sends it.", mail.to.join(", "));
    Ok(())
}

/// Save a draft for the first account, or discard a saved one.
///
/// Inputs: the core, the recipients, subject and Markdown body of a new
/// draft, or the id of a draft to discard. Returns an error if there is no
/// account or the store fails.
fn draft(core: &Core, to: Vec<String>, subject: String, body: String, discard: Option<i64>) -> anyhow::Result<()> {
    if let Some(id) = discard {
        let existed = core.store().delete_draft(DraftId(id))?;
        println!("{}", if existed { "Discarded; `rimu sync` removes it from the server." } else { "No such draft." });
        return Ok(());
    }
    let account = pick_account(core, None)?;
    let content = DraftContent {
        account: account.id,
        from: None,
        to,
        cc: Vec::new(),
        bcc: Vec::new(),
        subject,
        markdown: body,
        in_reply_to: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_secs() as i64;
    let id = core.store().save_draft(None, &content, now)?;
    println!("Saved draft {}; `rimu sync` uploads it to the server's Drafts mailbox.", id.0);
    Ok(())
}

/// Print the outbox of every account.
///
/// Input: the core. Returns an error if the store fails.
fn show_outbox(core: &Core) -> anyhow::Result<()> {
    for account in core.store().accounts()? {
        for item in core.store().outbox(account.id)? {
            let note = item.last_error.map(|e| format!(" ({e})")).unwrap_or_default();
            println!(
                "{:>4}  {:<7} {}  to {}{note}",
                item.id.0,
                item.state.as_str(),
                item.subject,
                item.rcpt_to.join(", ")
            );
        }
    }
    Ok(())
}

/// Send the due messages of an account's outbox, if any.
///
/// Inputs: the core, the account and its credential. Messages left being
/// sent by an earlier run that never finished are queued again first, or
/// parked as possibly delivered when the server may have them. Returns an error when mail is waiting but no server is known,
/// or when the connection fails.
async fn send_outbox(core: &Core, account: &Account, credential: &Credential) -> anyhow::Result<()> {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_secs() as i64;
    // A send of an earlier run whose end went out may have reached the server: it is parked for the user.
    let recovered = core.store().recover_interrupted_outgoing(account.id)?;
    if recovered > 0 {
        println!("{}: {recovered} interrupted while sending; they may have been delivered", account.email);
    }
    if core.store().due_outgoing(account.id, now)?.is_empty() {
        return Ok(());
    }
    // Accounts added before SMTP settings existed fall back to the usual guess.
    let guessed = account.imap.as_ref().map(|(imap_host, _)| (default_smtp_host(imap_host), 465));
    let Some((host, port)) = account.smtp.clone().or(guessed) else {
        bail!("mail is waiting but no SMTP server is configured")
    };
    let server = SmtpServer { host, port };
    let mut client = connect_smtp_with(&server, account.login_name(), credential).await?;
    let report = send_due(core, account.id, &mut client, !server.saves_sent_mail(), now).await?;
    // A failed QUIT loses nothing: the messages are already accepted.
    let _ = client.quit().await;
    println!("{}: {} sent, {} refused, {} deferred", account.email, report.sent, report.failed, report.deferred);
    Ok(())
}

/// Change a flag on a message and queue the change.
///
/// Inputs: the core, what to set, the message id and the folder it is in (a
/// role or name of the message's account). Returns an error if the message
/// is not in that folder.
fn mark(core: &Core, what: MarkKind, id: u64, mailbox: &str) -> anyhow::Result<()> {
    let (_, mailbox) = folders::holding(core, id, mailbox)?;
    let none = Flags::default();
    let (add, remove) = match what {
        MarkKind::Read => (Flags::SEEN, none),
        MarkKind::Unread => (none, Flags::SEEN),
        MarkKind::Star => (Flags::FLAGGED, none),
        MarkKind::Unstar => (none, Flags::FLAGGED),
    };
    match core.set_flags(mailbox, id, add, remove, Duration::ZERO)? {
        Some(_) => println!("Done locally; `rimu sync` sends it to the server."),
        None => println!("Nothing to change."),
    }
    Ok(())
}

/// Move a message and queue the move.
///
/// Inputs: the core, the message id, the destination (a role name or a
/// name fragment) and the folder it is in, both of the message's account.
/// Returns an error if either cannot be found or the message is not in it.
fn move_message(core: &Core, id: u64, to: &str, mailbox: &str) -> anyhow::Result<()> {
    let (account, mailbox) = folders::holding(core, id, mailbox)?;
    match MailboxRole::parse(&to.to_lowercase()) {
        Ok(role) => core.move_to_role(mailbox, id, role, Duration::ZERO)?,
        // Not a role name: treat it as a mailbox name.
        Err(_) => core.move_to(mailbox, id, folders::find(core, account, to)?, Duration::ZERO)?,
    };
    println!("Moved locally; `rimu sync` sends it to the server.");
    Ok(())
}

/// Run a search and print the hits.
///
/// Inputs: the core, the query and the maximum number of rows. Returns an
/// error if the search fails.
fn search(core: &Core, query: &str, limit: usize) -> anyhow::Result<()> {
    let started = Instant::now();
    let page = core.search(query, limit, 0)?;
    let took = started.elapsed();
    for row in &page.rows {
        let from = row.summary.from_name.as_deref().or(row.summary.from_email.as_deref()).unwrap_or("");
        let snippet: String =
            row.snippet.iter().map(|f| if f.hl { format!("[{}]", f.text) } else { f.text.clone() }).collect();
        println!("{:>6}  {:<24.24}  {}", row.summary.doc_id, from, row.summary.subject);
        if !snippet.trim().is_empty() {
            println!("{:>6}  {:<24}  {}", "", "", snippet.trim());
        }
    }
    println!("{} of {} results in {took:.1?}", page.rows.len(), page.total);
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::io::Write;
    use std::sync::{Arc, Mutex};

    use super::*;

    /// Log output kept in memory.
    #[derive(Clone, Default)]
    struct Captured(Arc<Mutex<Vec<u8>>>);

    impl Write for Captured {
        /// Append the bytes to the buffer.
        fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
            self.0.lock().unwrap().extend_from_slice(bytes);
            Ok(bytes.len())
        }

        /// Nothing is buffered.
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    #[test]
    fn found_servers_are_described_with_their_source() {
        let found = FoundServers {
            servers: rimu_sync::ServerSettings {
                imap: ImapServer { host: "imap.hoster.example".into(), port: 143, security: ImapSecurity::StartTls },
                smtp: SmtpServer { host: "smtp.hoster.example".into(), port: 465 },
            },
            username: Some("anna".into()),
            source: ServersSource::MailDomain,
            outside_domain: true,
        };
        assert_eq!(
            describe_servers(&found),
            "IMAP    imap.hoster.example:143 (STARTTLS)\nSMTP    smtp.hoster.example:465 (TLS)\nUser    anna\n\
             Source  published by the domain\nNote    the servers are outside the address's domain\n"
        );
    }

    /// Log one wire-level and one ordinary event under the filter `spec`.
    ///
    /// Input: the `RIMU_LOG` value. Returns what was written.
    fn log_with(spec: &str) -> String {
        let captured = Captured::default();
        let writer = captured.clone();
        let subscriber = tracing_subscriber::registry().with(log_layer(Some(spec), move || writer.clone()));
        tracing::subscriber::with_default(subscriber, || {
            let span = tracing::trace_span!("sync");
            let _entered = span.enter();
            tracing::trace!(target: "async_imap::imap_stream", "encode: A1 LOGIN me secret");
            tracing::debug!(target: "imap_proto", "parsed body");
            tracing::trace!(target: "ureq_proto::client", "token=secret");
            tracing::trace!(target: "rimu_sync", "ordinary trace");
            tracing::warn!(target: "async_imap", "connection warning");
        });
        let bytes = captured.0.lock().unwrap().clone();
        String::from_utf8(bytes).unwrap()
    }

    /// A message to Anna with its body given.
    fn mail_to_anna() -> NewMail {
        NewMail {
            to: vec!["anna@studio.example".into()],
            cc: Vec::new(),
            subject: "Invoice".into(),
            body: Some("Attached.".into()),
            reply_to: None,
            attachments: Vec::new(),
            signature: false,
        }
    }

    #[test]
    fn mail_of_an_account_that_signs_is_not_queued_by_this_tool() {
        for way in rimu_core::OutgoingSigning::ALL {
            let dir = tempfile::tempdir().unwrap();
            let core = Core::open(dir.path()).unwrap();
            let account = core.store().add_account("me@rimu.example", "Me").unwrap();
            core.set_sign_outgoing(account, Some(way)).unwrap();
            let refused = queue_mail(&core, None, mail_to_anna()).unwrap_err().to_string();
            assert!(refused.contains("signs its mail") && refused.contains("nothing was queued"), "{refused}");
            assert!(core.store().waiting_outgoing().unwrap().is_empty(), "nothing may wait to go out unsigned");
        }
    }

    #[test]
    fn mail_of_an_account_that_does_not_sign_is_queued() {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        core.store().add_account("me@rimu.example", "Me").unwrap();
        queue_mail(&core, None, mail_to_anna()).unwrap();
        assert_eq!(core.store().waiting_outgoing().unwrap().len(), 1);
    }

    #[test]
    fn wire_logs_stay_quiet_at_any_verbosity() {
        for spec in [
            "trace",
            "async_imap=trace,imap_proto=trace,ureq_proto=trace",
            "async_imap::imap_stream=trace",
            "[sync]=trace",
        ] {
            let out = log_with(spec);
            assert!(!out.contains("secret"), "{spec}: {out}");
            assert!(!out.contains("parsed body"), "{spec}: {out}");
            assert!(out.contains("connection warning"), "{spec}: {out}");
        }
        assert!(log_with("trace").contains("ordinary trace"));
    }

    #[test]
    fn filter_pins_wire_targets_to_warn() {
        for spec in [None, Some("trace"), Some("async_imap=trace")] {
            let shown = env_filter(spec).to_string();
            for target in WIRE_LOG_TARGETS {
                assert!(shown.contains(&format!("{target}=warn")), "{spec:?}: {shown}");
                assert!(!shown.contains(&format!("{target}=trace")), "{spec:?}: {shown}");
            }
        }
        for spec in [None, Some("not a [valid filter")] {
            let shown = env_filter(spec).to_string();
            assert!(shown.split(',').any(|directive| directive == "warn"), "{spec:?}: {shown}");
            assert!(!shown.contains("valid"), "{spec:?}: {shown}");
        }
    }

    #[test]
    fn wire_targets_match_by_crate() {
        assert!(is_wire_target("async_imap"));
        assert!(is_wire_target("async_imap::imap_stream"));
        assert!(is_wire_target("ureq_proto::client::recvresp"));
        assert!(!is_wire_target("async_imapx"));
        assert!(!is_wire_target("rimu_sync"));
        assert!(!is_wire_target("ureq"));
    }
}
