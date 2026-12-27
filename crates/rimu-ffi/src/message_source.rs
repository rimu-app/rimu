//! A message's source across the bridge: its raw bytes, its header fields
//! as they arrived, and messages opened from an `.eml` file.
//!
//! A message file is shown like stored mail without being stored: it gets a
//! message id of its own (from `rimu_core::FILE_MESSAGE_BASE` up) that every
//! reading method takes (`message_details`, the `render_message` family,
//! `attachment`, `inline_image`, `reply_draft`, `forward_draft`,
//! `message_language`), and a negative thread id that no conversation has.

use rimu_core::file_thread_id;

use crate::types::MessageRow;
use crate::{Result, Rimu};

/// One field of a message's header block.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct HeaderLine {
    /// The field name as written, without the colon.
    pub name: String,
    /// The value: unfolded, trimmed, with encoded words decoded.
    pub value: String,
}

#[uniffi::export]
impl Rimu {
    /// The raw bytes of a message, for "View Source" and "Save As".
    ///
    /// Input: the id of a stored message or an open message file. Returns
    /// the bytes exactly as stored or as read from the file, or `NotFound`
    /// (also for a message file that was closed).
    pub fn raw_message(&self, message_id: u64) -> Result<Vec<u8>> {
        Ok(self.core.raw_message(message_id)?)
    }

    /// Every field of a message's header block, in the order the file has
    /// them.
    ///
    /// Input: the id of a stored message or an open message file. Duplicates
    /// (every `Received`) are kept and nothing is sorted; values are
    /// unfolded and their encoded words decoded. Returns the fields, or
    /// `NotFound`.
    pub fn message_headers(&self, message_id: u64) -> Result<Vec<HeaderLine>> {
        Ok(self
            .core
            .message_headers(message_id)?
            .into_iter()
            .map(|field| HeaderLine { name: field.name, value: field.value })
            .collect())
    }

    /// Open a message from a file to show it, without adding it to the
    /// store or any account.
    ///
    /// Input: the file's bytes. Returns a row for it: `id` is the message
    /// id to read it by until [`Rimu::close_message_file`], `thread_id` a
    /// negative number unique to this opening, read, not starred, with no
    /// mailbox (so no mailbox actions), and date, subject, sender, preview
    /// and attachments as a stored message's row has them. Bytes that are
    /// not a message (empty, plain text, a picture, a PDF) give `Invalid`
    /// with the message "not a mail message".
    pub fn open_message_file(&self, bytes: Vec<u8>) -> Result<MessageRow> {
        let file = self.core.open_message_file(bytes)?;
        Ok(MessageRow {
            id: file.doc_id,
            thread_id: file_thread_id(file.doc_id),
            date: file.date,
            subject: file.subject,
            from_name: file.from_name,
            from_email: file.from_email,
            preview: file.preview,
            has_attachments: file.has_attachments,
            is_read: true,
            is_starred: false,
            snippet: Vec::new(),
            mailbox_id: None,
            thread_count: 1,
            meaning_only: false,
            snoozed_until: None,
            returned_at: None,
            is_answered: false,
            is_forwarded: false,
            mailbox_ids: Vec::new(),
        })
    }

    /// Forget a message opened from a file, when its window closes.
    ///
    /// Input: its id. Reading it afterwards gives `NotFound`; a reply to it
    /// sent later goes out without threading headers. An unknown id is
    /// ignored.
    pub fn close_message_file(&self, message_id: u64) {
        self.core.close_message_file(message_id);
    }

    /// Whether a message id is that of a message opened from a file.
    ///
    /// Input: the id. Returns true for every id given by
    /// [`Rimu::open_message_file`], also after it was closed; false for
    /// stored messages.
    pub fn is_message_file(&self, message_id: u64) -> bool {
        self.core.is_file_message(message_id)
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use rimu_store::{Flags, Location, MailboxRole};

    use crate::types::MessageLayout;
    use crate::{DraftInfo, Rimu, RimuError};

    /// An HTML message to the work address with an inline logo and a PDF.
    const FILE: &[u8] = b"Received: from mx.example.com\r\n\tby mail.example.org; Mon, 16 Nov 2026 10:00:01 +0000\r\n\
Message-ID: <file-1@example.com>\r\nFrom: Anna <anna@example.com>\r\nTo: work@example.org\r\n\
Subject: =?UTF-8?B?UXVhcnRlcmx5IHLDqXBvcnQ=?=\r\nDate: Mon, 16 Nov 2026 10:00:00 +0000\r\nMIME-Version: 1.0\r\n\
Content-Type: multipart/mixed; boundary=\"m\"\r\n\r\n\
--m\r\nContent-Type: multipart/related; boundary=\"r\"\r\n\r\n\
--r\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<p>The numbers are in.</p><img src=\"cid:logo@example.com\">\r\n\
--r\r\nContent-Type: image/png\r\nContent-ID: <logo@example.com>\r\nContent-Transfer-Encoding: base64\r\n\r\n\
iVBORw0KGgo=\r\n--r--\r\n\
--m\r\nContent-Type: application/pdf\r\nContent-Disposition: attachment; filename=\"report.pdf\"\r\n\
Content-Transfer-Encoding: base64\r\n\r\nJVBERi0xLjcK\r\n--m--\r\n";

    /// A plain message stored in the inbox.
    const STORED: &[u8] = b"Message-ID: <stored@x>\r\nFrom: Bob <bob@example.com>\r\nTo: me@example.com\r\n\
Subject: Lunch\r\n\r\nNoon?\r\n";

    /// A bridge with two accounts and one stored message.
    ///
    /// Returns the directory guard, the bridge and the stored message's id.
    fn fixture() -> (tempfile::TempDir, Arc<Rimu>, u64) {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let me = store.add_account("me@example.com", "Me").unwrap();
        store.add_account("work@example.org", "Me at work").unwrap();
        let inbox = store.upsert_mailbox(me, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
        let doc = rimu.core.ingest(&location, STORED).unwrap().doc_id;
        (dir, rimu, doc)
    }

    #[test]
    fn a_message_file_opens_as_a_row_and_closes() {
        let (_dir, rimu, stored) = fixture();
        let counts = rimu.message_counts().unwrap();
        let row = rimu.open_message_file(FILE.to_vec()).unwrap();
        assert_eq!(row.thread_id, -(row.id as i64));
        assert!(row.thread_id < 0);
        assert_eq!(row.subject, "Quarterly réport");
        assert_eq!((row.from_name.as_deref(), row.from_email.as_deref()), (Some("Anna"), Some("anna@example.com")));
        assert_eq!(row.preview, "The numbers are in.");
        assert_eq!(row.date, Some(1_794_823_200));
        assert!(row.has_attachments && row.is_read && !row.is_starred);
        assert!(row.snippet.is_empty() && !row.meaning_only);
        assert_eq!((row.mailbox_id, row.thread_count, row.snoozed_until, row.returned_at), (None, 1, None, None));
        assert_eq!(rimu.message_counts().unwrap().messages, counts.messages, "nothing was stored");

        assert!(rimu.is_message_file(row.id));
        assert!(!rimu.is_message_file(stored));
        assert_eq!(rimu.raw_message(row.id).unwrap(), FILE);
        assert_eq!(rimu.raw_message(stored).unwrap(), STORED);
        let headers = rimu.message_headers(row.id).unwrap();
        assert_eq!(
            (headers[0].name.as_str(), headers[0].value.as_str()),
            ("Received", "from mx.example.com by mail.example.org; Mon, 16 Nov 2026 10:00:01 +0000")
        );
        assert!(headers.iter().any(|h| h.name == "Subject" && h.value == "Quarterly réport"));
        assert_eq!(rimu.message_headers(stored).unwrap().len(), 4);

        rimu.close_message_file(row.id);
        assert!(matches!(rimu.raw_message(row.id), Err(RimuError::NotFound { .. })));
        assert!(matches!(rimu.message_headers(row.id), Err(RimuError::NotFound { .. })));
        rimu.close_message_file(row.id);
        assert!(rimu.is_message_file(row.id));
    }

    #[test]
    fn bytes_that_are_not_a_message_are_invalid() {
        let (_dir, rimu, _stored) = fixture();
        for bytes in
            [Vec::new(), b"just a note\n".to_vec(), b"%PDF-1.7\n1 0 obj\n".to_vec(), b"\x89PNG\r\n\x1a\n".to_vec()]
        {
            match rimu.open_message_file(bytes) {
                Err(RimuError::Invalid { message }) => assert_eq!(message, "not a mail message"),
                other => panic!("{other:?}"),
            }
        }
    }

    #[test]
    fn the_reader_calls_work_on_a_message_file() {
        let (_dir, rimu, _stored) = fixture();
        let row = rimu.open_message_file(FILE.to_vec()).unwrap();
        let id = row.id;
        let details = rimu.message_details(id).unwrap();
        assert_eq!(details.subject, "Quarterly réport");
        assert!(rimu.render_message(id, false).unwrap().document.contains("The numbers are in."));
        rimu.render_message_highlighted(id, false, vec!["numbers".into()]).unwrap();
        rimu.render_message_laid_out(id, true, Vec::new(), MessageLayout::Simplified).unwrap();
        assert_eq!(rimu.message_language(id).unwrap(), None, "too little text to tell");
        assert_eq!(rimu.attachment(id, 0).unwrap().unwrap().filename, "report.pdf");
        assert!(rimu.inline_image(id, "logo@example.com".into()).unwrap().is_some());
        assert!(rimu.invite_card(id).unwrap().is_none());
        assert!(rimu.unsubscribe_offer(id).unwrap().is_none());
        assert_eq!(rimu.draft_for_message(id).unwrap(), None);
        assert!(rimu.thread_outgoing(row.thread_id).unwrap().is_empty());
        assert!(rimu.thread_labels(row.thread_id).unwrap().is_empty());

        let forward = rimu.forward_draft(id).unwrap();
        assert_eq!(forward.forward_of, Some(id));
        assert_eq!(forward.from_address.as_deref(), Some("work@example.org"));
        assert!(forward.attachments.iter().any(|file| file.filename == "report.pdf"));
    }

    #[test]
    fn a_reply_to_a_message_file_is_saved_listed_and_queued_threaded() {
        let (_dir, rimu, _stored) = fixture();
        let row = rimu.open_message_file(FILE.to_vec()).unwrap();
        let reply: DraftInfo = rimu.reply_draft(row.id, false).unwrap();
        assert_eq!(reply.in_reply_to, Some(row.id));
        assert_eq!(reply.from_address.as_deref(), Some("work@example.org"));

        let saved = rimu.save_draft(None, reply).unwrap();
        let loaded = rimu.load_draft(saved).unwrap();
        assert_eq!(loaded.in_reply_to, Some(row.id));
        let entry = rimu.drafts().unwrap().into_iter().find(|draft| draft.id == saved).unwrap();
        assert_eq!((entry.in_reply_to, entry.reply_thread_id), (Some(row.id), Some(row.thread_id)));

        rimu.set_draft_forward_of(saved, Some(row.id)).unwrap();
        let entry = rimu.drafts().unwrap().into_iter().find(|draft| draft.id == saved).unwrap();
        assert_eq!((entry.forward_of, entry.forward_thread_id), (Some(row.id), Some(row.thread_id)));
        assert_eq!(rimu.load_draft(saved).unwrap().forward_of, Some(row.id));
        rimu.set_draft_forward_of(saved, None).unwrap();

        let outbox = rimu.send(loaded, Some(saved), 5).unwrap();
        let raw = rimu.core.store().outgoing_raw(rimu_store::OutboxId(outbox)).unwrap();
        let raw = String::from_utf8_lossy(&raw);
        assert!(raw.contains("In-Reply-To: <file-1@example.com>"), "{raw}");
        assert!(rimu.load_draft(saved).is_err(), "sending took the saved draft");
    }
}
