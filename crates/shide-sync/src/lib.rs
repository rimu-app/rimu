//! Shide's mail sync.
//!
//! Downloads mail over IMAP into the core. For now this is one full,
//! read-only pass per call ([`sync_account`]); IDLE, CONDSTORE / QRESYNC,
//! server-side actions and SMTP follow. See `docs/architecture.md`.

mod connect;
mod error;
mod roles;
mod sync;

pub use connect::{connect_tls, login, ImapServer, ImapStream};
pub use error::{Result, SyncError};
pub use sync::{sync_account, SyncReport};
