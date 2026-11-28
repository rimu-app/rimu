//! `shide`: a headless front end to the Shide core, for development.
//!
//! ```text
//! shide account add me@example.com --host imap.example.com
//! shide sync
//! shide search 'from:anna invoce is:unread'
//! ```

mod paths;
mod secrets;

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use anyhow::{bail, Context};
use clap::{Parser, Subcommand};
use shide_core::Core;
use shide_store::{Account, Flags, MailboxId, MailboxRole};
use shide_sync::{connect_tls, login, sync_account, watch_mailbox, ImapServer, SyncReport};

/// Messages indexed per batch after a sync.
const INDEX_BATCH: usize = 500;

/// Command-line arguments.
#[derive(Debug, Parser)]
#[command(name = "shide", version, about = "Headless Shide mail client (development tool)")]
struct Cli {
    /// Data directory (default: the platform's application data folder).
    #[arg(long, env = "SHIDE_DATA", global = true)]
    data: Option<PathBuf>,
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
    /// Download mail for every account, then index it.
    Sync,
    /// Sync, then stay connected and fetch new inbox mail as it arrives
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
        /// Message id, as printed by `shide search`.
        id: u64,
        /// Mailbox the message is in (name fragment or role).
        #[arg(long = "in", default_value = "inbox")]
        mailbox: String,
    },
    /// Move a message: `archive`, `trash`, `junk`, `inbox`, or a mailbox name.
    /// Sent on the next sync.
    Move {
        /// Message id, as printed by `shide search`.
        id: u64,
        /// Destination: a role or a mailbox name fragment.
        to: String,
        /// Mailbox the message is in (name fragment or role).
        #[arg(long = "in", default_value = "inbox")]
        mailbox: String,
    },
    /// Search local mail.
    Search {
        /// The query, e.g. 'from:anna invoce in:inbox'.
        query: String,
        /// Maximum number of results.
        #[arg(long, default_value_t = 20)]
        limit: usize,
    },
}

/// What `shide mark` sets.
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
        /// IMAP server host (implicit TLS).
        #[arg(long)]
        host: String,
        /// IMAP server port.
        #[arg(long, default_value_t = 993)]
        port: u16,
        /// Name to show for the account.
        #[arg(long, default_value = "")]
        name: String,
        /// Development only: keep the password in a private file under the
        /// data directory instead of the system keychain. Use it where the
        /// keychain cannot prompt, such as a remote shell.
        #[arg(long)]
        password_file: bool,
    },
    /// List accounts.
    List,
}

/// Parse arguments, run the command and report errors.
fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::try_from_env("SHIDE_LOG").unwrap_or_else(|_| "warn".into()))
        .with_writer(std::io::stderr)
        .init();
    let cli = Cli::parse();
    let dir = paths::data_dir(cli.data)?;
    let dir = dir.as_path();
    let core = Core::open(dir).with_context(|| format!("could not open the data directory {}", dir.display()))?;
    match cli.command {
        Command::Account(AccountCommand::Add { email, host, port, name, password_file }) => {
            add_account(&core, dir, &NewAccount { email, host, port, name, password_file })
        }
        Command::Account(AccountCommand::List) => list_accounts(&core),
        Command::Sync => tokio::runtime::Builder::new_multi_thread().enable_all().build()?.block_on(sync(&core, dir)),
        Command::Watch { account } => tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()?
            .block_on(watch(&core, dir, account.as_deref())),
        Command::Mark { what, id, mailbox } => mark(&core, what, id, &mailbox),
        Command::Move { id, to, mailbox } => move_message(&core, id, &to, &mailbox),
        Command::Search { query, limit } => search(&core, &query, limit),
    }
}

/// What `shide account add` was asked to do.
#[derive(Debug)]
struct NewAccount {
    /// E-mail address; also the IMAP user name.
    email: String,
    /// IMAP server host.
    host: String,
    /// IMAP server port.
    port: u16,
    /// Display name.
    name: String,
    /// Keep the password in a private file instead of the keychain.
    password_file: bool,
}

/// Add or update an account and store its password.
///
/// Inputs: the core, the data directory and the account details. The password
/// is read from the terminal without echo and saved in the keychain, or in a
/// private file when asked. Returns an error if the prompt, the secret store
/// or the store fails.
fn add_account(core: &Core, data_dir: &Path, new: &NewAccount) -> anyhow::Result<()> {
    let email = new.email.as_str();
    let password = rpassword::prompt_password(format!("Password (or app password) for {email}: "))?;
    if password.trim().is_empty() {
        bail!("no password entered");
    }
    // App passwords are often shown in groups; the spaces are not part of them.
    let password: String =
        if new.host.ends_with("gmail.com") { password.split_whitespace().collect() } else { password };
    let place = if new.password_file {
        format!("the private file {}", secrets::store_password_file(data_dir, email, &password)?.display())
    } else {
        secrets::store_password(email, &password)?;
        "the system keychain".to_string()
    };
    let account = core.store().add_account(email, &new.name)?;
    core.store().set_imap_server(account, &new.host, new.port)?;
    println!("Saved {email} ({}:{}). The password is in {place}.", new.host, new.port);
    Ok(())
}

/// Print the configured accounts.
///
/// Input: the core. Returns an error if the store fails.
fn list_accounts(core: &Core) -> anyhow::Result<()> {
    for account in core.store().accounts()? {
        match &account.imap {
            Some((host, port)) => println!("{}  {host}:{port}", account.email),
            None => println!("{}  (no server configured)", account.email),
        }
    }
    Ok(())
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
/// Input: the core. Returns the number of messages indexed.
fn index_all(core: &Core) -> anyhow::Result<usize> {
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
        None => accounts.into_iter().next().context("no accounts; run `shide account add` first")?,
    };
    let Some((host, port)) = account.imap.clone() else { bail!("no IMAP server configured") };
    let password = secrets::load_password(data_dir, &account.email)?;
    let stream = connect_tls(&ImapServer { host, port }).await?;
    let mut session = login(stream, &account.email, &password).await?;
    let report = sync_account(core, account.id, &mut session).await?;
    index_all(core)?;
    println!("{}: synced ({} downloaded). Watching INBOX; press Ctrl-C to stop.", account.email, report.downloaded);

    let stop = tokio::sync::Notify::new();
    let on_sync = |report: &SyncReport| {
        if report.downloaded + report.flag_changes + report.removed_copies == 0 {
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
    let watching = watch_mailbox(core, account.id, "INBOX", session, on_sync, &stop);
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
/// sync fails.
async fn sync_one(core: &Core, data_dir: &Path, account: &Account) -> anyhow::Result<()> {
    let Some((host, port)) = account.imap.clone() else { bail!("no IMAP server configured") };
    let password = secrets::load_password(data_dir, &account.email)?;
    let started = Instant::now();
    let stream = connect_tls(&ImapServer { host, port }).await?;
    let mut session = login(stream, &account.email, &password).await?;
    let report = sync_account(core, account.id, &mut session).await?;
    // A failed LOGOUT loses nothing: the sync is already stored.
    let _ = session.logout().await;
    println!(
        "{}: {} actions sent ({} refused), {} mailboxes, {} downloaded ({} new), {} flag changes, {} removed, {} deleted, {} unparseable, in {:.1?}",
        account.email,
        report.actions_applied,
        report.actions_rejected,
        report.mailboxes,
        report.downloaded,
        report.new_messages,
        report.flag_changes,
        report.removed_copies,
        report.deleted_messages,
        report.unparseable,
        started.elapsed()
    );
    Ok(())
}

/// Find the one mailbox a name fragment or role refers to.
///
/// Inputs: the core and the fragment. Returns the mailbox id, or an error
/// when nothing or more than one mailbox matches.
fn resolve_mailbox(core: &Core, fragment: &str) -> anyhow::Result<MailboxId> {
    let matches = core.store().mailboxes_matching(fragment)?;
    match matches.as_slice() {
        [one] => Ok(*one),
        [] => bail!("no mailbox matches {fragment:?}"),
        [_, _, ..] => {
            // Prefer an exact role or name over fragments ("inbox" also matches "Inbox/Old").
            for id in &matches {
                let mailbox = core.store().mailbox(*id)?;
                if mailbox.role.is_some_and(|r| r.as_str() == fragment) || mailbox.name.eq_ignore_ascii_case(fragment) {
                    return Ok(*id);
                }
            }
            bail!("{fragment:?} matches several mailboxes; be more specific")
        }
    }
}

/// Change a flag on a message and queue the change.
///
/// Inputs: the core, what to set, the message id and its mailbox. Returns an
/// error if the message is not in that mailbox.
fn mark(core: &Core, what: MarkKind, id: u64, mailbox: &str) -> anyhow::Result<()> {
    let mailbox = resolve_mailbox(core, mailbox)?;
    let none = Flags::default();
    let (add, remove) = match what {
        MarkKind::Read => (Flags::SEEN, none),
        MarkKind::Unread => (none, Flags::SEEN),
        MarkKind::Star => (Flags::FLAGGED, none),
        MarkKind::Unstar => (none, Flags::FLAGGED),
    };
    match core.set_flags(mailbox, id, add, remove, Duration::ZERO)? {
        Some(_) => println!("Done locally; `shide sync` sends it to the server."),
        None => println!("Nothing to change."),
    }
    Ok(())
}

/// Move a message and queue the move.
///
/// Inputs: the core, the message id, the destination (a role name or a
/// mailbox name fragment) and the source mailbox. Returns an error if either
/// mailbox cannot be found.
fn move_message(core: &Core, id: u64, to: &str, mailbox: &str) -> anyhow::Result<()> {
    let mailbox = resolve_mailbox(core, mailbox)?;
    match MailboxRole::parse(&to.to_lowercase()) {
        Ok(role) => core.move_to_role(mailbox, id, role, Duration::ZERO)?,
        // Not a role name: treat it as a mailbox name.
        Err(_) => core.move_to(mailbox, id, resolve_mailbox(core, to)?, Duration::ZERO)?,
    };
    println!("Moved locally; `shide sync` sends it to the server.");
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
