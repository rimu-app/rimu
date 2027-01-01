//! Writing mail: turn a Markdown draft into a message in the outbox.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use rimu_mime::{
    build_draft_message, build_message, envelope_recipients, new_message_id, no_extract, parse_message, DraftOriginal,
    OutgoingAttachment, OutgoingCalendar, OutgoingMessage,
};
use rimu_model::{Address, DocId, QuotedOriginal};
use rimu_render::markdown_to_email;
use rimu_store::{
    AccountId, AttachedFile, DraftAttachment, DraftId, InviteKey, MailKind, NewOutgoing, OriginalMark, OutboxId,
    OutgoingEncryption, SentCopy, SentMark, SignaturePlacement, StoredInviteAnswer,
};

use crate::actions::unix_now;
use crate::encrypted_mail::is_encrypted;
use crate::error::{CoreError, Result};
use crate::file_messages::is_file_id;
use crate::quoted::{join_html, join_text, signature_block, with_signature_after};
use crate::Core;

/// A message the user has written.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Draft {
    /// The account to send from.
    pub account: AccountId,
    /// The address of that account to send from (its own address or an
    /// alias); `None`, or an address the account does not have, means its
    /// default address.
    pub from: Option<String>,
    /// `To` recipients.
    pub to: Vec<Address>,
    /// `Cc` recipients.
    pub cc: Vec<Address>,
    /// `Bcc` recipients.
    pub bcc: Vec<Address>,
    /// Subject.
    pub subject: String,
    /// The body in Markdown.
    pub markdown: String,
    /// The message this one replies to, if any; sets the threading headers.
    pub in_reply_to: Option<DocId>,
    /// The message this one forwards, if any; puts it in that conversation
    /// while it waits in the outbox (no headers are set).
    pub forward_of: Option<DocId>,
    /// The original a forward carries apart from the Markdown, if any; it
    /// is sent after the Markdown, unchanged.
    pub quoted: Option<QuotedOriginal>,
    /// Files to send along. An inline image has an `inline_cid` and is
    /// referred to as `cid:<id>`: in the Markdown as `![alt](cid:<id>)`, or
    /// from the quoted original's HTML.
    pub attachments: Vec<OutgoingAttachment>,
    /// Whether this message gets the account's signature where the core is
    /// the one to add it, i.e. after a forward's quoted original. `None`
    /// leaves it to the account's choice for forwards.
    pub adds_signature: Option<bool>,
    /// Whether the message goes encrypted (and signed) or not at all.
    pub encrypt: bool,
    /// Whether a message to be encrypted may hold parts of an encrypted
    /// original among what the writer added
    /// ([`rimu_store::DraftContent::may_hold_original`]).
    pub may_hold_original: bool,
}

/// A saved draft's raw message, the draft's revision and, when it is to be
/// encrypted, where its original is.
type BuiltDraft = (Vec<u8>, i64, Option<DraftOriginal>);

impl Draft {
    /// What the message says about the original in it, for when it becomes a
    /// draft again. Returns `None` for one that is not to be encrypted.
    fn original(&self) -> Option<DraftOriginal> {
        self.encrypt.then_some(match (self.may_hold_original, &self.quoted) {
            (true, _) => DraftOriginal::Mixed,
            (false, Some(_)) => DraftOriginal::Apart,
            (false, None) => DraftOriginal::None,
        })
    }
}

/// The sender the user saw when Send was pressed. The account's default
/// address, its aliases and its signing can change before the message is
/// queued; it is queued only as it was shown.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExpectedSender {
    /// The sending address, as the account has it stored.
    pub email: String,
    /// The mark shown: how the message was to be signed. `None` when no
    /// mark was shown, which asks for nothing: the account's setting
    /// decides, and a message may still be queued to be signed.
    pub signing: Option<rimu_store::OutgoingSigning>,
}

/// How it is decided whether a message being queued is to be signed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Signing {
    /// By the account's setting and the sending address's certificate or
    /// key, as they are now.
    AsTheAccountSays,
    /// As the message was queued before it was cancelled: the way, or
    /// `None` for unsigned.
    AsBefore(Option<rimu_store::OutgoingSigning>),
}

/// What a saved draft was read at: its revision and its forward link.
type ReadAt = (i64, Option<DocId>);

/// Where a message being queued comes from.
#[derive(Clone, Copy)]
struct QueueSource<'a> {
    /// The saved draft it replaces, with the revision and forward link
    /// the draft was read at (`None` for whatever it has).
    saved: Option<(DraftId, Option<ReadAt>)>,
    /// The Message-ID that anchors its conversation when the draft's own
    /// links give none: a cancelled message queued again.
    conversation: Option<&'a str>,
    /// The sender the message must have, if the user was shown one.
    expected: Option<&'a ExpectedSender>,
    /// The draft's files as the user attached them, where they are sent
    /// otherwise.
    attached: &'a [AttachedFile],
}

/// A message built from a draft, ready for the outbox.
struct BuiltOutgoing {
    /// The complete raw message.
    raw: Vec<u8>,
    /// Envelope sender address.
    mail_from: String,
    /// Envelope recipient addresses.
    rcpt_to: Vec<String>,
    /// The Message-ID that anchors its conversation, if any.
    anchor: Option<String>,
    /// The start of its text.
    preview: String,
    /// How it is to be signed, if it is.
    sign: Option<rimu_store::OutgoingSigning>,
    /// How it is to be encrypted, if it is; it is signed with that then.
    encrypt: Option<OutgoingEncryption>,
    /// The signature put after its quoted original, empty for none.
    footer: String,
    /// The message to mark once this one was sent, if any.
    marks: Option<OriginalMark>,
}

impl BuiltOutgoing {
    /// The message as the store queues it.
    ///
    /// Inputs: the draft it was built from and its files as they were
    /// attached, where they are sent otherwise. Returns the outbox entry to add.
    fn outgoing<'a>(&'a self, draft: &'a Draft, attached: &'a [AttachedFile]) -> NewOutgoing<'a> {
        NewOutgoing {
            account: draft.account,
            raw: &self.raw,
            mail_from: &self.mail_from,
            rcpt_to: &self.rcpt_to,
            subject: &draft.subject,
            thread_anchor: self.anchor.as_deref(),
            preview: &self.preview,
            encrypt: self.encrypt,
            sign: self.sign,
            footer: Some(&self.footer),
            marks: self.marks,
            files: attached,
        }
    }
}

/// Which signature follows the quoted original of a message being built.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Footer {
    /// The account's, as it is now, when the draft's choice and the
    /// account's settings ask for one.
    AsTheAccountSays,
    /// What the message had when it was queued before it was cancelled:
    /// the block as written, or `None` for no signature there.
    AsBefore(Option<String>),
}

/// Put the smaller copies a cancelled message had back into its files.
///
/// Inputs: the files of the draft it became, changed in place, and the copies.
/// Returns the files as they are attached, for the message to keep.
fn as_it_was_sent(files: &mut [DraftAttachment], copies: Vec<SentCopy>) -> Vec<AttachedFile> {
    let mut regular = 0usize;
    let mut attached: Vec<AttachedFile> = Vec::with_capacity(files.len());
    for file in files.iter() {
        attached.push(AttachedFile {
            inline_cid: file.inline_cid.clone(),
            place: regular,
            filename: file.filename.clone(),
            mime: file.mime.clone(),
            reduce_file_size: file.reduce_file_size,
            data: None,
        });
        regular += usize::from(file.inline_cid.is_none());
    }
    for copy in copies {
        let Some(file) = files.get_mut(copy.attachment) else { continue };
        attached[copy.attachment].data = Some(std::mem::replace(&mut file.data, copy.data));
        (file.filename, file.mime) = (copy.filename, copy.mime);
    }
    attached
}

/// When a queued message may be sent.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SendTime {
    /// Once its undo-send delay has passed.
    AfterUndo(Duration),
    /// At a time the user chose, Unix seconds (scheduled).
    At(i64),
}

impl Core {
    /// Put a draft in the outbox.
    ///
    /// Inputs: the draft and the undo-send delay. The Markdown becomes the
    /// HTML part and, as written, the plain-text part; a quoted original
    /// follows it in both, as it is. `From` and the
    /// envelope sender are the draft's chosen address of the account with
    /// that address's display name (the account's default when none is
    /// chosen). A reply gets
    /// `In-Reply-To` and `References` from the original. The message is sent
    /// by the next sync after the delay. A reply or forward is anchored to
    /// the conversation of its original (the original's Message-ID), so the
    /// conversation shows it while it waits; the start of its text is kept
    /// for that row. Once it was sent, the original is marked as answered or
    /// forwarded (`Store::mark_original`). Returns the outbox id for [`Core::cancel_send`], or
    /// [`CoreError::NoRecipients`].
    pub fn send(&self, draft: &Draft, undo_window: Duration) -> Result<OutboxId> {
        self.send_replacing(draft, undo_window, None)
    }

    /// Put a draft in the outbox and delete the saved draft it was written
    /// in, in one store transaction: either the message is queued and the
    /// saved draft is gone, or neither happened.
    ///
    /// Inputs: the draft, the undo-send delay and the saved draft's id (or
    /// `None`; one that no longer exists is not an error). Otherwise as
    /// [`Core::send`]. Returns the outbox id, or [`CoreError::NoRecipients`].
    pub fn send_replacing(&self, draft: &Draft, undo_window: Duration, saved: Option<DraftId>) -> Result<OutboxId> {
        self.queue(draft, saved, SendTime::AfterUndo(undo_window), unix_now(), None, &[])
    }

    /// As [`Core::send_replacing`], only from the sender the user saw.
    ///
    /// Inputs: as [`Core::send_replacing`], that sender (`None` for
    /// whoever the draft resolves to), and the draft's files as the user
    /// attached them, where it holds what is sent instead: they come back
    /// when the message is taken back ([`Core::outgoing_to_draft`]). Returns
    /// the outbox id, or
    /// [`CoreError::SenderChanged`], with nothing queued and the saved
    /// draft as it is, when the message would go out from another
    /// address or without the signature that was shown.
    pub fn send_as_shown(
        &self,
        draft: &Draft,
        undo_window: Duration,
        saved: Option<DraftId>,
        expected: Option<&ExpectedSender>,
        attached: &[AttachedFile],
    ) -> Result<OutboxId> {
        self.queue(draft, saved, SendTime::AfterUndo(undo_window), unix_now(), expected, attached)
    }

    /// Put a draft in the outbox to be sent at a time the user chose ("Send
    /// Later"), deleting the saved draft it was written in in the same
    /// store transaction.
    ///
    /// Inputs: the draft, the saved draft's id (or `None`), the time to send
    /// it and the current time, Unix seconds. A time in the past makes it
    /// due at once. The entry is marked scheduled and the message is dated
    /// with its send time (or now, when that is past) while it waits; the
    /// date is set again when it goes out ([`Core::date_for_sending`]). Validation, threading
    /// and the copy in Sent are as for [`Core::send`]. Returns the outbox id,
    /// or [`CoreError::NoRecipients`].
    pub fn send_at(&self, draft: &Draft, saved: Option<DraftId>, send_at: i64, now: i64) -> Result<OutboxId> {
        self.queue(draft, saved, SendTime::At(send_at), now, None, &[])
    }

    /// As [`Core::send_at`], only from the sender the user saw.
    ///
    /// Inputs: as [`Core::send_at`], that sender and the files as attached
    /// (see [`Core::send_as_shown`]). Returns as
    /// [`Core::send_as_shown`].
    pub fn send_at_as_shown(
        &self,
        draft: &Draft,
        saved: Option<DraftId>,
        send_at: i64,
        now: i64,
        expected: Option<&ExpectedSender>,
        attached: &[AttachedFile],
    ) -> Result<OutboxId> {
        self.queue(draft, saved, SendTime::At(send_at), now, expected, attached)
    }

    /// Make a queued message due at once ("Send now"), scheduled or inside
    /// its undo-send delay; it is no longer scheduled.
    ///
    /// Input: the outbox id. Returns true when it was queued and is now due,
    /// false when it is being sent, sent, failed (use Retry) or gone.
    pub fn send_now(&self, id: OutboxId) -> Result<bool> {
        Ok(self.store().send_outgoing_now(id)?)
    }

    /// Date a claimed message for the moment it is handed to the server, if
    /// it was queued with "Send Later": such a message was built when it
    /// was queued, and goes at its time, earlier ("Send now") or later (the
    /// app was closed).
    ///
    /// Inputs: the outbox id, the message's bytes and the current time, Unix
    /// seconds. The new bytes replace the stored ones, so the copy filed in
    /// Sent is the message that went out. Returns the new bytes, or `None`
    /// for an ordinary message (dated when it was written) and for one that
    /// is not being sent.
    pub fn date_for_sending(&self, id: OutboxId, raw: &[u8], now: i64) -> Result<Option<Vec<u8>>> {
        if !self.store().outgoing_dated_on_send(id)? {
            return Ok(None);
        }
        let dated = rimu_mime::redate(raw, now);
        Ok(self.store().replace_outgoing_raw(id, &dated)?.then_some(dated))
    }

    /// The next time a queued message of any account falls due.
    ///
    /// Input: the current time, Unix seconds. Returns the earliest such time
    /// after `now`, or `None` when nothing waits for a time.
    pub fn next_outgoing_due(&self, now: i64) -> Result<Option<i64>> {
        Ok(self.store().next_outgoing_due(now)?)
    }

    /// Put a draft in the outbox with an iCalendar object as the last
    /// alternative of its body (an answer to an invitation) and remember the
    /// answer, in one store transaction: either both happen or neither does.
    ///
    /// Inputs: the draft, the undo-send delay, the calendar, the event and
    /// the answer to remember for it; `answered_at` is the current time (the
    /// message's date and the start of the delay). Otherwise as
    /// [`Core::send`]. Returns the outbox id and the answer remembered
    /// before, or [`CoreError::NoRecipients`].
    pub(crate) fn send_invite_answer(
        &self,
        draft: &Draft,
        undo_window: Duration,
        calendar: OutgoingCalendar,
        event: &InviteKey<'_>,
        answer: &StoredInviteAnswer,
    ) -> Result<(OutboxId, Option<StoredInviteAnswer>)> {
        let now = answer.answered_at;
        let source = QueueSource { saved: None, conversation: None, expected: None, attached: &[] };
        let built = self.build_to_queue(
            draft,
            &source,
            now,
            Some(calendar),
            Signing::AsTheAccountSays,
            &Footer::AsTheAccountSays,
        )?;
        let undo = undo_window.as_secs() as i64;
        Ok(self.store().enqueue_invite_answer(&built.outgoing(draft, &[]), event, answer, now, undo)?)
    }

    /// The body of [`Core::send_replacing`] and [`Core::send_at`]: queue a
    /// draft without a calendar.
    ///
    /// Inputs: the draft, the saved draft to delete (or `None`), when to send
    /// it, the current time, Unix seconds, the sender the user saw, if
    /// any, and the files as attached, where others are sent. Returns the outbox id, [`CoreError::NoRecipients`] or
    /// [`CoreError::SenderChanged`].
    fn queue(
        &self,
        draft: &Draft,
        saved: Option<DraftId>,
        when: SendTime,
        now: i64,
        expected: Option<&ExpectedSender>,
        attached: &[AttachedFile],
    ) -> Result<OutboxId> {
        self.queue_message(draft, saved, when, now, expected, attached)
    }

    /// Queue again a message that was taken back out of the Outbox with
    /// Cancel (Undo of "Moved to Drafts").
    ///
    /// Inputs: the saved draft the message became and the undo-send
    /// delay. The draft is read here, as one version: its content, how
    /// its message was to be signed and the signature that message had
    /// after its quoted original all come from the same save, and the
    /// message is queued, and the draft deleted, only while the draft is
    /// still at that version. A draft saved again meanwhile is read
    /// again, so what is queued is never older than what is saved.
    /// Unlike [`Core::send_replacing`] a message that came out of the
    /// Outbox and was not changed is queued to be signed as it was
    /// before it was cancelled, whatever the account's setting and the
    /// user's keys say by now: one that was to be signed still is (and
    /// stops in the Outbox with the reason if it cannot be), one that
    /// was not still is not; and the signature after its quoted original
    /// is the text it had then, or none, not the account's signature by
    /// now; and a picture it had as a smaller copy goes out as that copy.
    /// A draft that was changed since, or never came out of the
    /// Outbox, is queued as [`Core::send_replacing`] does. Returns the
    /// outbox id, [`CoreError::NoRecipients`], or a store error saying
    /// the draft is not found when it is gone.
    pub fn send_cancelled_again(&self, saved: DraftId, undo_window: Duration) -> Result<OutboxId> {
        self.send_cancelled_again_observed(saved, undo_window, &mut |_| {})
    }

    /// [`Core::send_cancelled_again`], telling the caller each time the
    /// draft was read. For tests, which save the draft again at that
    /// moment.
    ///
    /// Inputs: as [`Core::send_cancelled_again`], and a function called
    /// after each read of the draft, before its message is built, with
    /// the number of reads before this one. Returns as
    /// [`Core::send_cancelled_again`].
    #[doc(hidden)]
    pub fn send_cancelled_again_observed(
        &self,
        saved: DraftId,
        undo_window: Duration,
        loaded: &mut dyn FnMut(usize),
    ) -> Result<OutboxId> {
        let mut read = 0;
        // Each further turn needs a save committed during the one before.
        loop {
            let Some(version) = self.store().draft_version(saved)? else {
                return Err(rimu_store::StoreError::NotFound("draft").into());
            };
            loaded(read);
            let (signing, footer) = match version.cancelled_sign {
                Some(requirement) => {
                    // The same message again: the signature after its original
                    // is the one it was queued with, not the account's by now.
                    let footer = match version.cancelled_footer {
                        Some(block) => Footer::AsBefore(Some(block).filter(|block| !block.is_empty())),
                        // Cancelled before the signature was kept.
                        None => Footer::AsTheAccountSays,
                    };
                    (Signing::AsBefore(requirement), footer)
                }
                None => (Signing::AsTheAccountSays, Footer::AsTheAccountSays),
            };
            // The same message again goes where it was, also when what it
            // answered or forwarded is no longer stored.
            let conversation = version.cancelled_anchor.filter(|_| version.cancelled_sign.is_some());
            let read_at = (version.revision, version.forward_of);
            let mut content = version.content;
            let attached = as_it_was_sent(&mut content.attachments, version.sent_copies);
            let draft = self.draft_to_queue(saved, content, version.forward_of);
            let when = SendTime::AfterUndo(undo_window);
            let source = QueueSource {
                saved: Some((saved, Some(read_at))),
                conversation: conversation.as_deref(),
                expected: None,
                attached: &attached,
            };
            let queued = self.queue_message_with(&draft, source, when, unix_now(), signing, &footer)?;
            if let Some(id) = queued {
                return Ok(id);
            }
            read += 1;
        }
    }

    /// A saved draft's content as the draft to queue.
    ///
    /// Inputs: the saved draft's id, its content and the message the
    /// store links it to as a forward. A draft that answers or forwards
    /// a file message names that message while the file is open. Returns
    /// the draft, with every address as written.
    fn draft_to_queue(&self, id: DraftId, content: rimu_store::DraftContent, forward_of: Option<DocId>) -> Draft {
        let addresses =
            |list: Vec<String>| list.into_iter().map(|email| Address { name: None, email: Some(email) }).collect();
        Draft {
            account: content.account,
            from: content.from,
            to: addresses(content.to),
            cc: addresses(content.cc),
            bcc: addresses(content.bcc),
            subject: content.subject,
            markdown: content.markdown,
            in_reply_to: content.in_reply_to.or_else(|| self.draft_reply_file(id)),
            forward_of: forward_of.or_else(|| self.draft_forward_of_file(id)),
            quoted: content.quoted,
            attachments: content
                .attachments
                .into_iter()
                .map(|file| OutgoingAttachment {
                    filename: file.filename,
                    mime: file.mime,
                    data: file.data,
                    inline_cid: file.inline_cid,
                })
                .collect(),
            adds_signature: content.adds_signature,
            encrypt: content.encrypt,
            may_hold_original: content.may_hold_original,
        }
    }

    /// Build a draft's message and queue it.
    ///
    /// Inputs: the draft, the saved draft to delete (or `None`), when to
    /// send it, the current time, Unix seconds, the sender the user
    /// saw, if any, and the files as attached. It is signed as the account says. The
    /// sending address is resolved once: the `From` field, the envelope
    /// sender and the signing decision all use it. Returns the outbox id,
    /// [`CoreError::NoRecipients`], [`CoreError::SenderChanged`], or
    /// [`CoreError::SigningUnavailable`]
    /// (see [`Core::signs_from`]); on an error nothing is queued.
    fn queue_message(
        &self,
        draft: &Draft,
        saved: Option<DraftId>,
        when: SendTime,
        now: i64,
        expected: Option<&ExpectedSender>,
        attached: &[AttachedFile],
    ) -> Result<OutboxId> {
        let saved = saved.map(|saved| (saved, None));
        let source = QueueSource { saved, conversation: None, expected, attached };
        let queued =
            self.queue_message_with(draft, source, when, now, Signing::AsTheAccountSays, &Footer::AsTheAccountSays)?;
        // Without a revision to hold the draft to, a message is always queued.
        queued.ok_or_else(|| rimu_store::StoreError::NotFound("draft").into())
    }

    /// As [`Core::queue_message`], saying which signature follows the
    /// quoted original.
    ///
    /// Inputs: as [`Core::queue_message`], with the saved draft's
    /// revision and forward link the draft was read at (`None` for
    /// whatever it has),
    /// and the signature to put after the draft's quoted original. The
    /// signature that was put there is kept with the queued message.
    /// Returns as [`Core::queue_message`], or `None`, with nothing
    /// queued and the saved draft as it is, when that draft is not at
    /// the revision given, or has another link, by now.
    fn queue_message_with(
        &self,
        draft: &Draft,
        source: QueueSource<'_>,
        when: SendTime,
        now: i64,
        signing: Signing,
        footer: &Footer,
    ) -> Result<Option<OutboxId>> {
        let date = match when {
            SendTime::AfterUndo(_) => now,
            SendTime::At(at) => at.max(now),
        };
        let built = self.build_to_queue(draft, &source, date, None, signing, footer)?;
        let outgoing = built.outgoing(draft, source.attached);
        let queued = match (when, source.saved) {
            (SendTime::AfterUndo(undo_window), Some((saved, Some(read_at)))) => self
                .store()
                .enqueue_outgoing_replacing_version(&outgoing, saved, read_at, now, undo_window.as_secs() as i64)?,
            (SendTime::AfterUndo(undo_window), Some((saved, None))) => Some(self.store().enqueue_outgoing_replacing(
                &outgoing,
                Some(saved),
                now,
                undo_window.as_secs() as i64,
            )?),
            (SendTime::AfterUndo(undo_window), None) => {
                Some(self.store().enqueue_outgoing_replacing(&outgoing, None, now, undo_window.as_secs() as i64)?)
            }
            // A time the user chose is given to a draft as it is sent, never to a version read earlier.
            (SendTime::At(at), saved) => {
                Some(self.store().enqueue_outgoing_scheduled(&outgoing, saved.map(|(saved, _)| saved), now, at)?)
            }
        };
        Ok(queued)
    }

    /// Build a draft's message with everything the outbox keeps about it.
    ///
    /// Inputs: the draft, where the message comes from, its date, Unix
    /// seconds, an iCalendar object for the body, if any, how it is decided
    /// whether it is to be signed and which signature follows the quoted
    /// original. The user's public OpenPGP key goes with every message, in
    /// its `Autocrypt` field. Nothing is queued. Returns the message, or
    /// [`CoreError::NoRecipients`], [`CoreError::SenderChanged`],
    /// [`CoreError::SigningUnavailable`] (see [`Core::signs_from`]) or
    /// [`CoreError::CannotEncrypt`].
    fn build_to_queue(
        &self,
        draft: &Draft,
        source: &QueueSource<'_>,
        date: i64,
        calendar: Option<OutgoingCalendar>,
        signing: Signing,
        footer: &Footer,
    ) -> Result<BuiltOutgoing> {
        let QueueSource { saved, conversation, expected, attached: _ } = *source;
        let sender = self.store().sender_for(draft.account, draft.from.as_deref())?;
        // What is compared here is what is queued below: the address and
        // the way of signing are not looked up again. The address comes
        // first: how another one signs says nothing about this message,
        // and may not be known (`SigningUnavailable`).
        if expected.is_some_and(|shown| shown.email != sender.email) {
            return Err(CoreError::SenderChanged);
        }
        // Encrypted mail is signed inside the encryption with the same kind,
        // whatever the account does with other mail.
        let encrypt = if draft.encrypt {
            let people: Vec<Address> = draft.to.iter().chain(&draft.cc).cloned().collect();
            let queued_before = match signing {
                Signing::AsTheAccountSays => false,
                Signing::AsBefore(_) => true,
            };
            let has_bcc = !draft.bcc.is_empty();
            let now = unix_now();
            Some(self.encryption_to_queue(draft.account, &sender.email, &people, has_bcc, queued_before, now)?)
        } else {
            None
        };
        let sign = match signing {
            _ if encrypt.is_some() => None,
            Signing::AsTheAccountSays => self.signs_address(draft.account, &sender.email)?,
            Signing::AsBefore(requirement) => requirement,
        };
        if encrypt.is_none() && expected.is_some_and(|shown| shown.signing.is_some() && shown.signing != sign) {
            return Err(CoreError::SenderChanged);
        }
        let clock = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default();
        let message_id = new_message_id(&sender.email, clock.as_nanos());
        let (message, footer) = self.outgoing_message_from(draft, &sender, message_id, date, footer)?;
        let mut message = OutgoingMessage { calendar, ..message };
        if let Some((saved, _)) = saved {
            self.thread_restored_reply(&mut message, saved)?;
        }
        let recipients = envelope_recipients(&message);
        if recipients.is_empty() {
            return Err(CoreError::NoRecipients);
        }
        let raw = self.with_own_key(draft.account, &sender.email, build_message(&message), unix_now())?;
        // Taken out again when it is sent (`Core::encrypt_for_sending`).
        let raw = match draft.original() {
            Some(original) => original.written_in(&raw),
            None => raw,
        };
        let anchor = match (&message.in_reply_to, draft.forward_of) {
            (Some(original), _) => Some(original.clone()),
            (None, Some(source)) => self.store().message_header_id(source)?,
            (None, None) => None,
        }
        .or_else(|| conversation.map(str::to_owned));
        let preview = parse_message(&raw, &no_extract).map(|parsed| parsed.preview).unwrap_or_default();
        let marks = match (draft.in_reply_to, draft.forward_of) {
            // An answer to an invitation is no reply the user wrote; the invitation shows it itself.
            _ if message.calendar.is_some() => None,
            (Some(original), _) => Some(OriginalMark { original: Some(original), mark: SentMark::Answered }),
            (None, Some(original)) => Some(OriginalMark { original: Some(original), mark: SentMark::Forwarded }),
            (None, None) => None,
        };
        Ok(BuiltOutgoing {
            raw,
            mail_from: sender.email,
            rcpt_to: recipients,
            anchor,
            preview,
            sign,
            encrypt,
            footer,
            marks,
        })
    }

    /// Build the message for a draft.
    ///
    /// Inputs: the draft and the Message-ID to give it. The Markdown becomes
    /// the HTML part and, as written, the plain-text part. A quoted original
    /// follows it: in the HTML part after a marker comment, in the plain-text
    /// part after a blank line; the account's signature follows the original
    /// when it is placed at the very end (see
    /// [`Core::signature_after_quoted`], which honours the draft's
    /// `adds_signature` choice). A reply gets its threading headers from the
    /// original; a reply to a file message that is no longer open gets
    /// none. The sending address is resolved here; a caller that has
    /// resolved it already uses [`Core::outgoing_message_from`]. Returns
    /// the message, with `date` (Unix seconds) as its date.
    fn outgoing_message(&self, draft: &Draft, message_id: String, date: i64) -> Result<OutgoingMessage> {
        let sender = self.store().sender_for(draft.account, draft.from.as_deref())?;
        Ok(self.outgoing_message_from(draft, &sender, message_id, date, &Footer::AsTheAccountSays)?.0)
    }

    /// As [`Core::outgoing_message`], from a sending address that is
    /// resolved already.
    ///
    /// Inputs: the draft, the address its `From` field gets (what
    /// `Store::sender_for` gave the caller), the Message-ID and the date,
    /// Unix seconds. Queueing resolves the sender once and passes it
    /// here, so a change of the account's default address or aliases
    /// meanwhile cannot put one address in `From` and another in the
    /// envelope and the signing decision. `footer` says which signature
    /// follows a quoted original. Returns the message and the signature
    /// block that was put after its quoted original (`-- ` line first),
    /// empty when none was.
    fn outgoing_message_from(
        &self,
        draft: &Draft,
        sender: &rimu_store::SenderAddress,
        message_id: String,
        date: i64,
        footer: &Footer,
    ) -> Result<(OutgoingMessage, String)> {
        let (in_reply_to, references) = match draft.in_reply_to {
            Some(doc_id) => match self.readable_message(doc_id) {
                Ok(original) => {
                    let parsed = parse_message(&original, &no_extract).ok_or(CoreError::NotAMessage)?;
                    let mut references = parsed.references;
                    references.push(parsed.message_id.clone());
                    (Some(parsed.message_id), references)
                }
                // A file closed since (the app was restarted with the draft
                // saved): the reply goes out unthreaded.
                Err(_) if is_file_id(doc_id) => (None, Vec::new()),
                Err(error) => return Err(error),
            },
            None => (None, Vec::new()),
        };
        let body = markdown_to_email(&draft.markdown);
        let (text, html, added) = match &draft.quoted {
            Some(quoted) => {
                let block = match footer {
                    Footer::AsTheAccountSays => self.signature_after_quoted(draft)?,
                    Footer::AsBefore(block) => block.clone(),
                };
                let quoted = match &block {
                    Some(block) => with_signature_after(quoted, block),
                    None => quoted.clone(),
                };
                (join_text(&body.text, &quoted.text), join_html(&body.html, &quoted.html), block.unwrap_or_default())
            }
            None => (body.text, body.html, String::new()),
        };
        let message = OutgoingMessage {
            message_id,
            date,
            from: Address {
                name: Some(sender.display_name.clone()).filter(|name| !name.is_empty()),
                email: Some(sender.email.clone()),
            },
            to: draft.to.clone(),
            cc: draft.cc.clone(),
            bcc: draft.bcc.clone(),
            subject: draft.subject.clone(),
            text,
            html: Some(html),
            in_reply_to,
            references,
            attachments: draft.attachments.clone(),
            calendar: None,
        };
        Ok((message, added))
    }

    /// The signature to put after a draft's quoted original.
    ///
    /// Input: a draft with a quoted original (a forward, or a reply, which
    /// is the one that answers a message). The account's
    /// signature goes there when the account places its signature at the
    /// very end and the draft's `adds_signature` allows it: `Some(true)`
    /// signs whatever the account's switch for that kind of mail says,
    /// `Some(false)` never signs, and `None` follows the account's switch
    /// for forwards or for replies.
    /// Anywhere else the signature is part of the Markdown, where the editor
    /// puts it; a draft whose Markdown already carries the signature block
    /// (written before the choice changed) is not signed twice, and a blank
    /// signature adds nothing. Returns the block to add, or `None`.
    fn signature_after_quoted(&self, draft: &Draft) -> Result<Option<String>> {
        let account = self.store().account(draft.account)?;
        let options = account.signature_options;
        let at_end = match options.placement {
            SignaturePlacement::AfterText => false,
            SignaturePlacement::AtEnd => true,
        };
        // A draft that carries its original is a reply when it answers a message, else a forward.
        let kind = if draft.in_reply_to.is_some() { MailKind::Reply } else { MailKind::Forward };
        let wanted = match draft.adds_signature {
            Some(choice) => choice,
            None => options.signs(kind),
        };
        if !at_end || !wanted {
            return Ok(None);
        }
        Ok(signature_block(&account.signature)
            .filter(|block| !draft.markdown.replace("\r\n", "\n").contains(block.as_str())))
    }

    /// Render a saved draft as the message to keep in the server's Drafts mailbox.
    ///
    /// Inputs: the saved draft, the account whose server it goes to and the
    /// stable Message-ID its versions share. Returns the raw message, with
    /// its `Bcc` header so the recipients survive on the server (it is never
    /// what gets sent), and the draft's revision it was made from, to pass to
    /// [`rimu_store::Store::mark_draft_uploaded`]. A draft that is to be sent encrypted is
    /// encrypted to the user's own key, its `Bcc` inside only. Returns `None` when nothing may be
    /// uploaded there: the draft is gone, it now belongs to another account,
    /// or it is to be encrypted and none of the user's keys can be used now. If the message it replied to is gone, the draft is
    /// rendered without threading headers; a draft answering a file
    /// message gets them while that file is open.
    pub fn saved_draft_message(
        &self,
        id: DraftId,
        account: AccountId,
        message_id: &str,
    ) -> Result<Option<(Vec<u8>, i64)>> {
        let Some((raw, revision, original)) = self.build_saved_draft(id, account, message_id)? else {
            return Ok(None);
        };
        let Some(original) = original else { return Ok(Some((raw, revision))) };
        let from = parse_message(&raw, &no_extract)
            .and_then(|parsed| parsed.from.into_iter().find_map(|address| address.email))
            .unwrap_or_default();
        Ok(self.encrypted_draft(account, &from, &original.written_in(&raw))?.map(|raw| (raw, revision)))
    }

    /// A saved draft as [`Core::saved_draft_message`] renders it, never
    /// encrypted: to compare with, not to upload.
    ///
    /// Inputs and result: as [`Core::saved_draft_message`], whatever keys the
    /// user has.
    pub(crate) fn saved_draft_readable(
        &self,
        id: DraftId,
        account: AccountId,
        message_id: &str,
    ) -> Result<Option<(Vec<u8>, i64)>> {
        Ok(self.build_saved_draft(id, account, message_id)?.map(|(raw, revision, _)| (raw, revision)))
    }

    /// The message of a saved draft, not encrypted.
    ///
    /// Inputs: as [`Core::saved_draft_message`]. Returns the raw message, the
    /// draft's revision and, when it is to be encrypted, where its original
    /// is, or `None` when the draft is gone or belongs to another account.
    fn build_saved_draft(&self, id: DraftId, account: AccountId, message_id: &str) -> Result<Option<BuiltDraft>> {
        let Some((mut content, revision)) = self.store().draft_to_upload(id, account)? else {
            return Ok(None);
        };
        if content.in_reply_to.is_none() {
            content.in_reply_to = self.draft_reply_file(id);
        }
        let addresses =
            |list: &[String]| list.iter().map(|email| Address { name: None, email: Some(email.clone()) }).collect();
        let reply_exists = match content.in_reply_to {
            Some(doc_id) if is_file_id(doc_id) => self.file_is_open(doc_id),
            Some(doc_id) => self.store().message_account(doc_id).is_ok(),
            None => false,
        };
        let draft = Draft {
            account: content.account,
            from: content.from,
            to: addresses(&content.to),
            cc: addresses(&content.cc),
            bcc: addresses(&content.bcc),
            subject: content.subject,
            markdown: content.markdown,
            in_reply_to: content.in_reply_to.filter(|_| reply_exists),
            forward_of: None,
            quoted: content.quoted,
            attachments: content
                .attachments
                .into_iter()
                .map(|a| OutgoingAttachment {
                    filename: a.filename,
                    mime: a.mime,
                    data: a.data,
                    inline_cid: a.inline_cid,
                })
                .collect(),
            adds_signature: content.adds_signature,
            encrypt: content.encrypt,
            may_hold_original: content.may_hold_original,
        };
        let mut message = self.outgoing_message(&draft, message_id.to_string(), unix_now())?;
        self.thread_restored_reply(&mut message, id)?;
        Ok(Some((build_draft_message(&message), revision, draft.original())))
    }

    /// Let a reply restored from a backup name the message it answers while
    /// that message is not downloaded yet.
    ///
    /// Inputs: the message built from the draft and the saved draft. A
    /// message that has its threading headers is left as it is.
    fn thread_restored_reply(&self, message: &mut OutgoingMessage, saved: DraftId) -> Result<()> {
        if message.in_reply_to.is_none() {
            if let Some(target) = self.store().restored_reply_target(saved)? {
                message.references = vec![target.clone()];
                message.in_reply_to = Some(target);
            }
        }
        Ok(())
    }

    /// Take a message back out of the outbox and keep nothing of it. What
    /// the user wrote is taken back with [`Core::outgoing_to_draft`].
    ///
    /// Input: the outbox id. Returns true when the message had not been sent
    /// and is now discarded, false when it is already on its way (being
    /// sent or sent).
    pub fn cancel_send(&self, id: OutboxId) -> Result<bool> {
        Ok(self.store().cancel_outgoing(id)?)
    }

    /// File a message the SMTP server has just accepted in its account's
    /// Sent mailbox locally, so its conversation shows it as delivered at
    /// once; the server's copy takes its place when it is downloaded. Of an
    /// encrypted one the row says what the search choice lets it.
    ///
    /// Inputs: the account, the outbox id and the raw bytes that were sent.
    /// Returns true when it was filed, false when the account has no Sent
    /// mailbox yet; [`CoreError::NotAMessage`] for unparseable bytes.
    pub fn file_sent_locally(&self, account: AccountId, id: OutboxId, raw: &[u8]) -> Result<bool> {
        let parsed = self.listed(raw, &no_extract).ok_or(CoreError::NotAMessage)?;
        let Some(filed) = self.store().file_sent_locally(account, id, raw, &parsed)? else { return Ok(false) };
        if is_encrypted(raw) {
            self.mark_found(filed.doc_id, raw)?;
        } else {
            self.store().found_not_encrypted(&[filed.doc_id])?;
        }
        Ok(true)
    }
}
