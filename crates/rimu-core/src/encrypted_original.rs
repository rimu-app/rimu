//! What a reply to or a forward of encrypted mail carries of it. Rimu
//! sends unencrypted mail only, so nothing that was inside the encryption
//! goes into such a draft by itself: the draft starts without the original,
//! its files and a subject that was hidden, and the user may ask for them
//! ([`Core::encrypted_original`]).

use rimu_mime::{no_extract, parse_message, OutgoingAttachment};
use rimu_model::{DocId, QuotedOriginal};

use crate::compose::Draft;
use crate::encrypted_mail::{is_encrypted, EncryptionStatus};
use crate::error::{CoreError, Result};
use crate::reply::{forward_subject, reply_subject};
use crate::Core;

/// The subject answered in place of one that was inside the encryption.
const WITHHELD_SUBJECT: &str = "Encrypted message";

/// How a draft answers a message.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AnswerKind {
    /// A reply, to the sender or to everyone.
    Reply,
    /// A forward.
    Forward,
}

/// What a reply to or a forward of an encrypted message leaves out.
#[derive(Debug, Clone, PartialEq)]
pub struct EncryptedOriginal {
    /// The draft's subject with the original's own subject in it.
    pub subject: String,
    /// The subject the draft has while the original is left out; the same
    /// as `subject` when the original's was readable by everyone anyway.
    pub withheld_subject: String,
    /// The original as a reply or a forward carries it, decrypted.
    pub quoted: QuotedOriginal,
    /// The files that go with it: the images its text shows, and for a
    /// forward its attachments.
    pub attachments: Vec<OutgoingAttachment>,
}

impl Core {
    /// Whether a message is encrypted mail that opens with the user's keys,
    /// so that an answer to it could give away what was inside.
    ///
    /// Input: the id of a stored or file message. Returns false for mail
    /// that is not encrypted and for mail that does not open, of which
    /// there is nothing to give away; the not-found error as
    /// [`Core::raw_message`].
    pub fn opens_encrypted(&self, doc_id: DocId) -> Result<bool> {
        Ok(match self.encryption_status(doc_id)? {
            Some(EncryptionStatus::OpenedPgp { .. } | EncryptionStatus::OpenedSmime { .. }) => true,
            Some(EncryptionStatus::NoKey { .. } | EncryptionStatus::Damaged) | None => false,
        })
    }

    /// Whether a saved draft answers encrypted mail and it is known what the
    /// draft holds of it.
    ///
    /// Inputs: the message the draft answers or forwards, whether the draft
    /// carries an original apart from its text, and its Markdown. Returns
    /// true when the message is encrypted mail that opens, except for a
    /// draft that quotes in its text and carries no original (one begun in
    /// another mail program): it may hold the original there, so nothing
    /// may be said about it. False when the message is gone.
    pub fn draft_answers_encrypted(&self, answered: Option<DocId>, has_quoted: bool, markdown: &str) -> bool {
        let quotes_in_text = || markdown.lines().any(|line| line.trim_start().starts_with('>'));
        answered.is_some_and(|doc_id| self.opens_encrypted(doc_id).unwrap_or(false))
            && (has_quoted || !quotes_in_text())
    }

    /// What was left out of a reply to or a forward of an encrypted message.
    ///
    /// Inputs: the id of the message and how it is answered. Returns `None`
    /// for a message whose answers leave nothing out (see
    /// [`Core::opens_encrypted`]); errors as [`Core::reply_draft`].
    pub fn encrypted_original(&self, doc_id: DocId, kind: AnswerKind) -> Result<Option<EncryptedOriginal>> {
        if !self.opens_encrypted(doc_id)? {
            return Ok(None);
        }
        let whole = match kind {
            AnswerKind::Reply => self.whole_reply_draft(doc_id, false)?,
            AnswerKind::Forward => self.whole_forward_draft(doc_id)?,
        };
        let withheld_subject = self.withheld_subject(doc_id, kind)?;
        Ok(whole.quoted.map(|quoted| EncryptedOriginal {
            subject: whole.subject,
            withheld_subject,
            quoted,
            attachments: whole.attachments,
        }))
    }

    /// A draft that answers a message, without anything that was inside its
    /// encryption.
    ///
    /// Inputs: the message, how it is answered and the draft with the whole
    /// original. Returns the draft unchanged for a message that is not
    /// encrypted; else without the original and its files, and with a
    /// subject everyone could read already. Mail that does not open is
    /// treated the same: there is nothing of it to carry, and a key that
    /// goes away while the draft is made gives nothing away.
    pub(crate) fn withholding(&self, doc_id: DocId, kind: AnswerKind, whole: Draft) -> Result<Draft> {
        if !is_encrypted(&self.raw_message(doc_id)?) {
            return Ok(whole);
        }
        let subject = self.withheld_subject(doc_id, kind)?;
        Ok(Draft { subject, quoted: None, attachments: Vec::new(), ..whole })
    }

    /// The subject of an answer that gives nothing away.
    ///
    /// Inputs: an encrypted message and how it is answered.
    /// Returns the original's subject with the usual prefix when its outer
    /// header shows the same one, else [`WITHHELD_SUBJECT`] with it.
    fn withheld_subject(&self, doc_id: DocId, kind: AnswerKind) -> Result<String> {
        let subject_of =
            |raw: &[u8]| parse_message(raw, &no_extract).map(|parsed| parsed.subject).ok_or(CoreError::NotAMessage);
        let outer = subject_of(&self.raw_message(doc_id)?)?;
        let inner = subject_of(&self.readable_message(doc_id)?)?;
        let shown = if outer == inner { outer.as_str() } else { WITHHELD_SUBJECT };
        Ok(match kind {
            AnswerKind::Reply => reply_subject(shown),
            AnswerKind::Forward => forward_subject(shown),
        })
    }
}
