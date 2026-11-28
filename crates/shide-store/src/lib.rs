//! Shide's local store: SQLite metadata plus content-addressed raw message
//! files.
//!
//! The database holds only what lists, threading, sync and filters need;
//! message bodies stay in the raw files. See `docs/architecture.md`.

mod accounts;
mod actions;
mod addresses;
mod blobs;
mod db;
mod error;
mod ingest;
mod outbox;
mod query;
mod schema;
mod threading;
mod types;

pub use actions::{Action, ActionId, ActionKind};
pub use addresses::AddressSuggestion;
pub use blobs::ContentHash;
pub use db::Store;
pub use error::{Result, StoreError};
pub use outbox::{NewOutgoing, OutboxId, OutboxItem, OutboxState};
pub use types::{
    Account, AccountId, Flags, Ingested, Location, Mailbox, MailboxId, MailboxRole, MessageSummary, SyncCursor,
    ThreadId,
};
