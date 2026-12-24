//! Versions of a draft on the server: reading one as a draft, and telling
//! whether one says what the local draft says.

use rimu_mime::{attachment_data, no_extract, parse_message_uncapped};
use rimu_model::Address;
use rimu_store::{AccountId, DraftAttachment, DraftContent, MailboxId, UnchangedDraft};

use crate::error::{CoreError, Result};
use crate::reply::addressed_to;
use crate::Core;

/// A message read as a draft.
pub(crate) struct MessageAsDraft {
    /// Its content.
    pub(crate) content: DraftContent,
    /// The `Message-ID` of the message it answers, if any.
    pub(crate) answers: Option<String>,
}

impl Core {
    /// Read a message as a draft that can be edited here.
    ///
    /// Inputs: the account and the raw message. Returns its recipients,
    /// subject, plain text as the Markdown body and regular attachments, or
    /// [`CoreError::NotAMessage`].
    pub(crate) fn message_as_draft(&self, account: AccountId, raw: &[u8]) -> Result<MessageAsDraft> {
        let parsed = parse_message_uncapped(raw, &no_extract).ok_or(CoreError::NotAMessage)?;
        let emails = |list: &[Address]| list.iter().filter_map(|address| address.email.clone()).collect::<Vec<_>>();
        let regular = parsed.attachments.iter().filter(|attachment| !attachment.inline).count();
        let attachments = (0..regular)
            .filter_map(|index| attachment_data(raw, index))
            .map(|file| DraftAttachment {
                filename: file.filename,
                mime: file.mime,
                inline_cid: None,
                reduce_file_size: false,
                data: file.data,
            })
            .collect();
        let mine = self.own_addresses(account)?;
        let content = DraftContent {
            account,
            from: addressed_to(&mine, parsed.from.iter()),
            to: emails(&parsed.to),
            cc: emails(&parsed.cc),
            bcc: emails(&parsed.bcc),
            subject: parsed.subject.clone(),
            markdown: parsed.body_text.replace("\r\n", "\n"),
            in_reply_to: None,
            quoted: None,
            attachments,
            adds_signature: None,
        };
        let answers = parsed.in_reply_to.first().or(parsed.references.last()).cloned();
        Ok(MessageAsDraft { content, answers })
    }

    /// Find the server copies of drafts from before the store kept them.
    ///
    /// Inputs: the account and its Drafts mailbox, just synced. For each
    /// unchanged draft without a known copy, the stored messages with its
    /// `Message-ID` there are compared with it: one that says the same is
    /// its copy. When there are messages and none does, another client may
    /// have changed the draft, or this one was not fully told apart: the
    /// draft gets a `Message-ID` of its own, so that both are kept. Returns
    /// how many drafts were separated so.
    pub fn recognise_draft_copies(&self, account: AccountId, mailbox: MailboxId) -> Result<usize> {
        let mut separated = 0;
        for draft in self.store().drafts_without_copies(account)? {
            let versions = self.store().draft_versions_in(mailbox, &draft.message_id)?;
            let mut own = Vec::new();
            for (message, _) in &versions {
                match self.store().raw_message(*message) {
                    Ok(raw) if self.says_the_same(account, &draft, &raw)? => own.push(*message),
                    Ok(_) => {}
                    Err(e) => tracing::warn!(message, error = %e, "could not read a server version of a draft"),
                }
            }
            for message in &own {
                self.store().recognise_draft_copy(draft.id, *message)?;
            }
            if own.is_empty() && !versions.is_empty() {
                self.store().separate_draft(draft.id, account, &draft.message_id)?;
                separated += 1;
            }
        }
        Ok(separated)
    }

    /// Whether a server version of a draft has the content of the local one.
    ///
    /// Inputs: the account, the local draft and the raw server version. The
    /// draft matches as it would be uploaded, or as it was when it was
    /// taken over from such a message. Returns false also when the draft is
    /// gone or the message cannot be read.
    fn says_the_same(&self, account: AccountId, draft: &UnchangedDraft, raw: &[u8]) -> Result<bool> {
        let Ok(version) = self.message_as_draft(account, raw) else {
            return Ok(false);
        };
        let Some((uploaded, _)) = self.saved_draft_message(draft.id, account, &draft.message_id)? else {
            return Ok(false);
        };
        Ok(same_content(&version.content, &self.message_as_draft(account, &uploaded)?.content)
            || same_content(&version.content, &self.store().draft(draft.id)?))
    }
}

/// Whether two drafts say the same to the same people.
///
/// Inputs: the drafts. Compares recipients, subject, text (whitespace
/// aside, which clients wrap differently) and attached files. Returns true
/// when all are equal.
fn same_content(one: &DraftContent, other: &DraftContent) -> bool {
    let people = |draft: &DraftContent| {
        [&draft.to, &draft.cc, &draft.bcc].map(|list| list.iter().map(|email| email.to_lowercase()).collect::<Vec<_>>())
    };
    let words = |text: &str| text.split_whitespace().map(String::from).collect::<Vec<_>>();
    let files = |draft: &DraftContent| {
        let regular = draft.attachments.iter().filter(|file| file.inline_cid.is_none());
        regular.map(|file| (file.filename.clone(), file.data.clone())).collect::<Vec<_>>()
    };
    people(one) == people(other)
        && words(&one.subject) == words(&other.subject)
        && words(&one.markdown) == words(&other.markdown)
        && files(one) == files(other)
}
