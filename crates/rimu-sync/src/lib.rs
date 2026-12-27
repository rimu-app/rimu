//! Rimu's mail sync.
//!
//! Downloads mail over IMAP into the core, one full pass per call
//! ([`sync_account`]), and watches one mailbox over IDLE ([`watch_mailbox`]).
//! Also replays queued actions, sends mail over SMTP, manages folders, finds
//! an account's servers and signs in with OAuth. See `docs/architecture.md`.

mod actions;
mod batches;
mod commands;
mod connect;
mod copied_moves;
mod credential;
mod deletions;
mod discovery;
mod drafts;
mod error;
mod forwarded;
mod hosting;
mod kept_files;
mod mailboxes;
mod oauth;
mod push;
mod refusals;
mod roles;
mod run;
mod setup;
mod smtp;
mod starttls;
mod sync;
mod timeout;
mod upload;
mod watch;

pub use actions::{flush_actions, FlushReport};
pub use connect::{connect_tls, login, login_with, ImapConnection, ImapServer, ImapStream};
pub use credential::{with_credential, Credential, CredentialSource};
pub use discovery::{find_servers, FoundServers, ServersSource};
pub use drafts::{sync_drafts, DraftsReport};
pub use error::{ConnectProblem, Result, SyncError};
pub use hosting::{mail_hosted_by_google, mail_hosted_by_microsoft};
pub use mailboxes::{
    create_mailbox, create_mailbox_in, create_mailbox_in_on, create_mailbox_on, delete_mailbox, delete_mailbox_on,
    move_mailbox, move_mailbox_on, rename_mailbox, rename_mailbox_on, MailboxDeletion, MailboxRename,
};
pub use oauth::{sign_in, OAuthClient, OAuthCredentials, OAuthProvider, OAuthTokens};
pub use push::{push_inbox, PushEvent};
pub use run::{deliver_account, run_account, run_account_with, DeliveryReport, RunReport};
pub use setup::{check_login, google_servers, guess_servers, microsoft_servers, ServerSettings};
pub use smtp::{connect_smtp, connect_smtp_with, send_due, SendReport, SmtpServer};
pub use sync::{sync_account, sync_account_with, SyncProgress, SyncReport};
pub use watch::watch_mailbox;
