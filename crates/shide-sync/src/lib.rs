//! Shide's mail sync.
//!
//! Downloads mail over IMAP into the core. For now this is one full,
//! read-only pass per call ([`sync_account`]) plus push for one mailbox over
//! IDLE ([`watch_mailbox`]); QRESYNC,
//! server-side actions and SMTP follow. See `docs/architecture.md`.

mod actions;
mod connect;
mod drafts;
mod error;
mod push;
mod roles;
mod run;
mod setup;
mod smtp;
mod sync;
mod timeout;
mod watch;

pub use actions::{flush_actions, FlushReport};
pub use connect::{connect_tls, login, ImapServer, ImapStream};
pub use drafts::{sync_drafts, DraftsReport};
pub use error::{Result, SyncError};
pub use push::{push_inbox, PushEvent};
pub use run::{run_account, run_account_with, RunReport};
pub use setup::{check_login, guess_servers, ServerSettings};
pub use smtp::{connect_smtp, send_due, SendReport, SmtpServer};
pub use sync::{sync_account, sync_account_with, SyncProgress, SyncReport};
pub use watch::watch_mailbox;
