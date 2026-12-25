//! What a row may show of its message while encrypted mail is not searched.
//!
//! With "Search encrypted mail" on, the row of an encrypted message says what
//! is inside: its subject, the start of its text, its files. Once that is off
//! none of it may be shown, also not while the row still has it: the message
//! was not listed again yet, its file cannot be read, or nobody looked yet
//! whether it is encrypted. Each row records whether it is known to say
//! nothing from inside (`message.outside_only`, written together with the
//! text, see [`TextSource`]). One that is not is *withheld* while the choice
//! is off. That is one SQL condition, [`withheld!`], and every query that
//! hands out such a text, and both searches, use it. So the choice holds for
//! all of them from the transaction that stores it.

use rimu_model::DocId;
use rusqlite::params;

use crate::db::Store;
use crate::error::Result;

/// The list preview of an encrypted message of which nothing from inside is
/// shown.
pub const ENCRYPTED_PREVIEW: &str = encrypted_preview!();

/// [`ENCRYPTED_PREVIEW`], to be put into SQL.
macro_rules! encrypted_preview {
    () => {
        "Encrypted message"
    };
}
pub(crate) use encrypted_preview;

/// SQL for whether the subject, the preview and the files in the row of a
/// message may not be shown. Input: the message's alias, a literal.
macro_rules! withheld {
    ($message:literal) => {
        concat!(
            "(",
            $message,
            ".outside_only = 0 AND NOT EXISTS
                (SELECT 1 FROM setting WHERE name = 'search-encrypted-mail' AND value = '1'))"
        )
    };
}
pub(crate) use withheld;

/// SQL for whether a rule must not go by the subject and the files in the row
/// of a message: they are withheld, or stand in for a header that could not
/// be read ([`TextSource::StandIn`]). Input: the message's alias, a literal.
macro_rules! unknown_to_rules {
    ($message:literal) => {
        concat!(
            "(",
            $crate::withheld::withheld!($message),
            " OR (",
            $message,
            ".encrypted = 1 AND ",
            $message,
            ".encryption_known = 0))"
        )
    };
}
pub(crate) use unknown_to_rules;

/// SQL for the subject to show of a message, empty when it is withheld.
/// Input: the message's alias, a literal.
macro_rules! shown_subject {
    ($message:literal) => {
        concat!("iif(", $crate::withheld::withheld!($message), ", '', ", $message, ".subject)")
    };
}
pub(crate) use shown_subject;

/// SQL for the preview to show of a message. A withheld one is
/// [`ENCRYPTED_PREVIEW`] for mail known to be encrypted, and otherwise empty.
/// Input: the message's alias, a literal.
macro_rules! shown_preview {
    ($message:literal) => {
        concat!(
            "iif(",
            $crate::withheld::withheld!($message),
            ", iif(",
            $message,
            ".encrypted, '",
            $crate::withheld::encrypted_preview!(),
            "', ''), ",
            $message,
            ".preview)"
        )
    };
}
pub(crate) use shown_preview;

/// SQL for whether to show that a message has attachments, false when that is
/// withheld. Input: the message's alias, a literal.
macro_rules! shown_has_attachments {
    ($message:literal) => {
        concat!("iif(", $crate::withheld::withheld!($message), ", 0, ", $message, ".has_attachments)")
    };
}
pub(crate) use shown_has_attachments;

/// Where the text of a message's row is from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TextSource {
    /// The message, which is not encrypted.
    Plain,
    /// The outer header of an encrypted message, and nothing else.
    Outside,
    /// The inside of an encrypted message.
    Inside,
    /// Nothing: the row of an encrypted message had something from inside,
    /// and its file could not be read when that was to go. What the row says
    /// stands in for its outer header until it can be read: it is looked at
    /// again ([`Store::messages_to_look_at`]), and no rule goes by it.
    StandIn,
}

impl TextSource {
    /// Whether the message is encrypted.
    pub fn is_encrypted(self) -> bool {
        match self {
            Self::Plain => false,
            Self::Outside | Self::Inside | Self::StandIn => true,
        }
    }

    /// Whether the text was read from the message.
    pub fn is_known(self) -> bool {
        match self {
            Self::Plain | Self::Outside | Self::Inside => true,
            Self::StandIn => false,
        }
    }

    /// Whether the text says nothing from inside an encrypted message.
    pub fn is_outside_only(self) -> bool {
        match self {
            Self::Plain | Self::Outside | Self::StandIn => true,
            Self::Inside => false,
        }
    }
}

impl Store {
    /// The messages whose subject, preview and files are withheld now, the
    /// newest first.
    ///
    /// Input: the most messages wanted. Returns their ids; none while
    /// encrypted mail is searched.
    pub fn withheld_messages(&self, limit: usize) -> Result<Vec<DocId>> {
        self.message_ids(
            concat!("SELECT m.id FROM message m WHERE ", withheld!("m"), " ORDER BY m.date DESC, m.id DESC LIMIT ?1"),
            limit,
        )
    }

    /// The messages to look at: nobody knows yet whether they are encrypted,
    /// their row has a stand-in ([`TextSource::StandIn`]), or they are withheld ([`Store::withheld_messages`]).
    ///
    /// Returns their ids, the newest first.
    pub fn messages_to_look_at(&self) -> Result<Vec<DocId>> {
        self.message_ids(
            concat!(
                "SELECT m.id FROM message m WHERE m.encryption_known = 0 OR ",
                withheld!("m"),
                " ORDER BY m.date DESC, m.id DESC LIMIT ?1"
            ),
            i64::MAX as usize,
        )
    }

    /// Whether a message is one of [`Store::messages_to_look_at`].
    ///
    /// Input: the message. Returns false for an unknown one.
    pub fn is_to_be_looked_at(&self, doc_id: DocId) -> Result<bool> {
        self.read(|conn| {
            Ok(conn
                .prepare_cached(concat!(
                    "SELECT 1 FROM message m WHERE m.id = ?1 AND (m.encryption_known = 0 OR ",
                    withheld!("m"),
                    ")"
                ))?
                .exists([doc_id as i64])?)
        })
    }

    /// Whether the row of a message is known to say nothing from inside an
    /// encrypted message.
    ///
    /// Input: the message. Returns true for an unknown one, which has no row.
    pub fn says_only_the_outside(&self, doc_id: DocId) -> Result<bool> {
        self.read(|conn| {
            Ok(!conn
                .prepare_cached("SELECT 1 FROM message WHERE id = ?1 AND outside_only = 0")?
                .exists([doc_id as i64])?)
        })
    }

    /// Have the system's search drop what it has of some messages, as far as
    /// they are withheld.
    ///
    /// Input: messages that cannot be read, so nobody can tell what the
    /// system may show of them. They are fed again once they are not withheld
    /// any more.
    pub fn withdraw_withheld_from_system_search(&self, ids: &[DocId]) -> Result<()> {
        if ids.is_empty() {
            return Ok(());
        }
        self.write(|tx| {
            let mut is_withheld =
                tx.prepare_cached(concat!("SELECT 1 FROM message m WHERE m.id = ?1 AND ", withheld!("m")))?;
            for id in ids {
                if is_withheld.exists([*id as i64])? {
                    crate::encrypted_mail::leave_system_search(tx, *id as i64)?;
                }
            }
            Ok(())
        })
    }

    /// Run a query for message ids. Inputs: the statement and its limit.
    fn message_ids(&self, sql: &str, limit: usize) -> Result<Vec<DocId>> {
        self.read(|conn| {
            let ids = conn
                .prepare_cached(sql)?
                .query_map(params![limit as i64], |row| row.get::<_, i64>(0).map(|id| id as DocId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(ids)
        })
    }
}
