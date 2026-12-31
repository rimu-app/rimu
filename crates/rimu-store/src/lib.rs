//! Rimu's local store: SQLite metadata plus content-addressed raw message
//! files.
//!
//! The database holds only what lists, threading, sync and filters need;
//! message bodies stay in the raw files. See `docs/architecture.md`.

mod accounts;
mod actions;
mod addresses;
mod arrival_dates;
mod attached_files;
mod backup;
mod batches;
mod blobs;
mod blocked_senders;
mod conversation_actions;
mod conversations;
mod copied_moves;
mod counts;
mod damage;
mod db;
mod deletions;
mod draft_copies;
mod drafts;
mod encrypted_mail;
mod error;
mod fence;
mod garbled_text;
mod hosts;
mod html_previews;
mod imap_security;
mod ingest;
mod invite_answers;
mod invite_versions;
mod kept_files;
mod labels;
mod left_drafts;
mod lost_undos;
mod made_copies;
mod mailbox_admin;
mod mailbox_name;
mod outbox;
mod outgoing_encryption;
mod outgoing_signing;
mod outgoing_threads;
mod private_dir;
mod private_file;
mod query;
#[cfg(test)]
mod query_plans;
mod reading_order;
mod remote_senders;
mod rule_queue;
mod rules;
mod saved_searches;
mod scans;
mod schema;
mod sender_list;
mod sender_logos;
mod sender_repair;
mod senders;
mod sent_marks;
mod signing_keys;
mod snooze;
mod stale_index;
#[cfg(test)]
mod synthetic_id_tests;
mod system_search;
mod templates;
mod threading;
mod tracker_list;
mod types;
mod unreadable_files;
mod unsubscribe_requests;
mod waiting;
mod withheld;

pub use accounts::{RemovedRows, UnsentDraft};
pub use actions::{Action, ActionId, ActionKind, ActionTarget, Claim, LabelCopy, Refused, ToSend, UndoneActions};
pub use addresses::{AddressSuggestion, Contact};
pub use attached_files::{AttachedFile, SentCopy};
pub use backup::{
    automatic_backups, backup_summary, recover, recover_keeping_unsent, AccountToSignIn, AutomaticBackup, Backup,
    BackupError, BackupFile, BackupKind, BackupSummary, Counts, DraftData, LocalData, LostFile, LostFiles, LostParts,
    OmissionReason, OmittedFile, OmittedFiles, Origin, OutboxData, PgpKeyData, RecoveryPlaces, RecoveryReport,
    RestoreReport, UnsentAsDraft, BACKUP_EXTENSION,
};
pub use batches::{BatchId, BatchKind, BatchStatus, BatchTarget, BatchUndo, QueuedBatch};
pub use blobs::{CompressionPass, ContentHash};
pub use blocked_senders::BlockedSender;
pub use conversations::{Conversation, ConversationFilter, Scope};
pub use copied_moves::{CopiedMove, CopiedMoveId, ServerPlace};
pub use damage::StoreProblem;
pub use db::Store;
pub use deletions::{may_delete_for_good, DeletionPart, DeletionPlan, DeletionScope, OtherCopy};
pub use draft_copies::{CopyPlace, DraftCopy, DraftCopyId, SettledDrafts, UnchangedDraft};
pub use drafts::{DraftAttachment, DraftContent, DraftId, DraftRemoval, DraftSummary, DraftUpload, DraftVersion};
pub use error::{Result, StoreError};
pub use fence::{Fenced, PassFence, Superseded};
pub use hosts::{host_is_or_under, is_gmail_host};
pub use imap_security::ImapSecurity;
pub use invite_answers::{InviteAnswer, InviteKey, StoredInviteAnswer};
pub use invite_versions::InviteVersion;
pub use labels::label_spelling;
pub use left_drafts::{GoingDrafts, LeftDraft, NO_ACCOUNT};
pub use lost_undos::{LostUndo, LostUndoKind};
pub use made_copies::KnownUids;
pub use mailbox_admin::{
    delimiter_for, is_below, subtree_of, AppliedListing, FolderToDelete, ListedMailbox, MailboxAdminEpoch,
    MailboxAdminGuard, MailboxAdminTurn, MailboxDeleteSummary, MailboxRenamed, FALLBACK_DELIMITER,
};
pub use mailbox_name::{decode_mailbox_name, encode_mailbox_name};
pub use outbox::{
    NewOutgoing, OutboxId, OutboxItem, OutboxState, RemovedOutgoing, TakenDraft, MAY_HAVE_BEEN_DELIVERED,
};
pub use outgoing_encryption::{OutgoingEncryption, RecipientPgpKey};
pub use outgoing_signing::OutgoingSigning;
pub use private_dir::{create_private_dir, restrict_to_owner};
pub use reading_order::ReadingStart;
pub use rule_queue::{Arrival, InboxMessage};
pub use rules::{
    MatchMode, RemovedRule, Rule, RuleAction, RuleActionKind, RuleCondition, RuleDraft, RuleError, RuleField, RuleId,
    RuleProblem, RuleTest,
};
pub use saved_searches::{SavedSearch, SavedSearchId, SavedSearchSort};
pub use scans::{QueuedScan, ScanStart, WaitingScan, MAX_ATTEMPTS};
pub use sender_logos::{CachedLogo, LogoSource};
pub use senders::SenderAddress;
pub use sent_marks::{OriginalMark, SentMark};
pub use signing_keys::{MergedPgpKey, NewPgpKey, PgpKeyAddress, PgpKeySource, StoredCertificate, StoredPgpKey};
pub use stale_index::{IndexKind, StaleEntry};
pub use templates::{SaveTemplate, Template, TemplateFile, TemplateId, TEMPLATE_FILES_LIMIT};
pub use tracker_list::{CachedTrackerList, TrackerListCheck};
pub use types::{
    Account, AccountId, AuthKind, CopyIdentity, Flags, Ingested, Location, MailKind, Mailbox, MailboxId, MailboxRole,
    MessageSummary, SignatureOptions, SignaturePlacement, SyncCursor, ThreadId,
};
pub use unreadable_files::MessageFile;
pub use withheld::{TextSource, ENCRYPTED_PREVIEW};
