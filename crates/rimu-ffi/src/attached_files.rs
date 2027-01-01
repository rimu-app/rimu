//! The files of a message being sent as the user attached them. The message
//! keeps what it does not say itself, for the draft it becomes when it is
//! taken back.

use rimu_store::AttachedFile;

use crate::types::DraftFile;

/// The files of a draft being sent as the user attached them, for the message
/// to keep while it waits.
///
/// Input: the files as they are sent. Returns those that the message does not
/// hold as they were attached: a picture in the text, which is sent without
/// its name, and one the user chose to send smaller.
pub(crate) fn attached_files(files: &[DraftFile]) -> Vec<AttachedFile> {
    let mut attached = Vec::new();
    let mut regular = 0usize;
    for file in files {
        let place = regular;
        regular += usize::from(file.inline_cid.is_none());
        if file.inline_cid.is_none() && !file.reduce_file_size && file.original.is_none() {
            continue;
        }
        let (filename, mime, data) = match &file.original {
            Some(original) => (&original.filename, &original.mime, Some(original.data.clone())),
            None => (&file.filename, &file.mime, None),
        };
        attached.push(AttachedFile {
            inline_cid: file.inline_cid.clone(),
            place,
            filename: filename.clone(),
            mime: mime.clone(),
            reduce_file_size: file.reduce_file_size,
            data,
        });
    }
    attached
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use rimu_store::{Flags, Location, MailboxRole, SignatureOptions, SignaturePlacement};

    use crate::types::{DraftFile, DraftInfo, OriginalFile, QuotedOriginal};
    use crate::{unix_now, Rimu};

    /// The message that is answered or forwarded.
    const ASKED: &[u8] = b"Message-ID: <ask@x.example>\r\nFrom: Ann <ann@x.example>\r\nTo: me@example.com\r\n\
Subject: Plans\r\n\r\nWell?\r\n";

    /// Open the core of a directory, as after the app was started again: once
    /// the background work of the one before let go of it.
    fn open(dir: &std::path::Path) -> Arc<Rimu> {
        let until = std::time::Instant::now() + std::time::Duration::from_secs(20);
        loop {
            match Rimu::open(dir.to_string_lossy().into_owned(), false) {
                Ok(rimu) => return rimu,
                Err(error) => assert!(std::time::Instant::now() < until, "{error}"),
            }
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
    }

    /// A file of a draft. Inputs: its name, its content id and whether it is
    /// to be sent smaller. Its bytes are its name, ten times.
    fn file(name: &str, inline_cid: Option<&str>, reduce_file_size: bool) -> DraftFile {
        let data = name.repeat(10).into_bytes();
        let inline_cid = inline_cid.map(String::from);
        DraftFile {
            filename: name.into(),
            mime: "image/png".into(),
            data,
            inline_cid,
            reduce_file_size,
            original: None,
        }
    }

    /// A draft as the app sends it: a picture to be reduced is a smaller copy
    /// of another type, unless its name says that nothing would be saved.
    fn as_sent(draft: &DraftInfo) -> DraftInfo {
        let mut sent = draft.clone();
        for file in &mut sent.attachments {
            if file.reduce_file_size && !file.filename.starts_with("tiny") {
                let filename = std::mem::replace(&mut file.filename, "copy.jpg".into());
                let mime = std::mem::replace(&mut file.mime, "image/jpeg".into());
                let data = std::mem::replace(&mut file.data, format!("small {filename}").into_bytes());
                file.original = Some(OriginalFile { filename, mime, data });
            }
        }
        sent
    }

    /// A core with an account that has an alias and a signature at the very
    /// end, a stored message and a plain draft of that account.
    fn fixture(dir: &std::path::Path) -> (Arc<Rimu>, u64, DraftInfo) {
        let rimu = open(dir);
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        store.add_sender_address(account, "alias@example.com", "Alias").unwrap();
        store.set_signature(account, "Best,\nMe").unwrap();
        let options = SignatureOptions { placement: SignaturePlacement::AtEnd, ..SignatureOptions::default() };
        store.set_signature_options(account, &options).unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
        let asked = rimu.core.ingest(&location, ASKED).unwrap().doc_id;
        let draft = DraftInfo {
            account_id: account.0,
            from_address: Some("me@example.com".into()),
            to: vec!["bob@example.com".into()],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "Photos".into(),
            markdown: "See".into(),
            in_reply_to: None,
            forward_of: None,
            attachments: Vec::new(),
            quoted: None,
            adds_signature: None,
            expected_sender: None,
            answers_encrypted: false,
            encrypt: false,
            may_hold_original: false,
        };
        (rimu, asked, draft)
    }

    /// Everything a user can choose in a message, one by one: it is as it was
    /// in the draft that a message taken back becomes, when the app ended
    /// right after the message was queued and again right after it was taken
    /// back.
    #[test]
    fn a_message_taken_back_is_the_draft_that_was_sent() {
        type Change = fn(&mut DraftInfo, u64, QuotedOriginal);
        const PICTURE: &str = "See ![a](cid:a@rimu)";
        let fields: [(&str, Change); 21] = [
            ("nothing else", |_, _, _| {}),
            ("the sender", |draft, _, _| draft.from_address = Some("alias@example.com".into())),
            ("To", |draft, _, _| draft.to = vec!["bob@example.com".into(), "R\u{e9}mi@example.com".into()]),
            ("Cc", |draft, _, _| draft.cc = vec!["carol@example.com".into()]),
            ("Bcc", |draft, _, _| draft.bcc = vec!["hidden@example.com".into()]),
            ("the subject", |draft, _, _| draft.subject = "Re: \u{421}\u{447}\u{451}\u{442}  \u{2014} a, \"b\"".into()),
            ("the Markdown", |draft, _, _| {
                draft.markdown = "# A\n\n- *b*\n- [c](https://x.example)\n\n> d\n\n    e".into()
            }),
            ("the answer", |draft, asked, _| draft.in_reply_to = Some(asked)),
            ("the forward", |draft, asked, quoted| {
                draft.forward_of = Some(asked);
                draft.quoted = Some(quoted);
                draft.adds_signature = Some(true);
            }),
            ("a file", |draft, _, _| draft.attachments = vec![file("\u{441}\u{447}\u{451}\u{442} a.pdf", None, false)]),
            ("a picture", |draft, _, _| {
                draft.markdown = PICTURE.into();
                draft.attachments = vec![file("a.png", Some("a@rimu"), false)];
            }),
            ("a smaller file", |draft, _, _| draft.attachments = vec![file("a.png", None, true)]),
            ("a smaller picture", |draft, _, _| {
                draft.markdown = PICTURE.into();
                draft.attachments = vec![file("a.png", Some("a@rimu"), true)];
            }),
            ("a file that cannot be smaller", |draft, _, _| draft.attachments = vec![file("tiny.png", None, true)]),
            ("files of each kind", |draft, _, _| {
                draft.markdown = PICTURE.into();
                draft.attachments = vec![
                    file("a.png", Some("a@rimu"), true),
                    file("b.pdf", None, false),
                    file("c.png", None, true),
                    file("c.png", None, false),
                    file("tiny.png", None, true),
                    file("d.png", None, true),
                ];
            }),
            ("a picture of the original", |draft, _, quoted| {
                draft.quoted = Some(QuotedOriginal { html: quoted.html + "<img src=\"cid:a%40rimu\">", ..quoted });
                draft.adds_signature = Some(false);
                draft.attachments = vec![file("a.png", Some("a@rimu"), false), file("b.png", None, true)];
            }),
            ("a picture nothing shows", |draft, _, _| {
                draft.attachments = vec![file("a.png", Some("a@rimu"), false), file("b.png", None, true)];
            }),
            ("the signature", |draft, _, quoted| {
                draft.quoted = Some(quoted);
                draft.adds_signature = Some(true);
            }),
            ("no signature", |draft, _, quoted| {
                draft.quoted = Some(quoted);
                draft.adds_signature = Some(false);
            }),
            ("no text", |draft, _, _| draft.markdown = String::new()),
            ("no subject", |draft, _, _| draft.subject = String::new()),
        ];
        for (what, change) in fields {
            for later in [false, true] {
                let dir = tempfile::tempdir().unwrap();
                let (rimu, asked, mut draft) = fixture(dir.path());
                let quoted = rimu.core.forward_draft(asked).unwrap().quoted.unwrap().into();
                change(&mut draft, asked, quoted);
                let saved = rimu.save_draft(None, draft.clone()).unwrap();
                rimu.set_draft_forward_of(saved, draft.forward_of).unwrap();
                assert_eq!(rimu.load_draft(saved).unwrap(), draft, "{what}");
                let queued = if later {
                    rimu.send_scheduled(as_sent(&draft), Some(saved), unix_now() + 3600).unwrap()
                } else {
                    rimu.send(as_sent(&draft), Some(saved), 600).unwrap()
                };
                drop(rimu);

                let rimu = open(dir.path());
                assert!(rimu.drafts().unwrap().is_empty(), "{what}");
                let taken = rimu.outgoing_to_draft(queued).unwrap().expect(what);
                assert_eq!(taken.draft, draft, "{what}, scheduled {later}");
                drop(rimu);

                let rimu = open(dir.path());
                assert_eq!(rimu.load_draft(taken.draft_id).unwrap(), draft, "{what}, scheduled {later}");
                assert!(rimu.outbox(draft.account_id).unwrap().is_empty(), "{what}");
            }
        }
    }

    /// The names and bytes of a waiting message's files.
    fn files_of(rimu: &Rimu, queued: i64) -> Vec<(String, Vec<u8>)> {
        let queued = rimu_store::OutboxId(queued);
        let name = |at| rimu.core.outgoing_attachment(queued, at).unwrap().map(|file| (file.filename, file.data));
        (0..).map_while(name).collect()
    }

    /// Undo of Cancel sends the smaller copies again, and the message can be
    /// taken back once more with the originals; after an edit of the draft the
    /// copies are gone, on the disk too.
    #[test]
    fn undo_of_cancel_sends_the_smaller_copy_again() {
        let dir = tempfile::tempdir().unwrap();
        let (rimu, _, mut draft) = fixture(dir.path());
        draft.attachments = vec![file("a.png", None, true), file("b.pdf", None, false)];
        let mut queued = rimu.send(as_sent(&draft), None, 600).unwrap();
        let sent = files_of(&rimu, queued);
        assert_eq!(sent[0], ("copy.jpg".to_string(), b"small a.png".to_vec()));
        for _ in 0..2 {
            let taken = rimu.outgoing_to_draft(queued).unwrap().unwrap();
            assert_eq!(taken.draft, draft);
            assert!(rimu.draft_is_cancelled_message(taken.draft_id).unwrap());
            queued = rimu.send_cancelled_again(taken.draft_id, 600).unwrap();
            assert_eq!(files_of(&rimu, queued), sent);
        }
        let taken = rimu.outgoing_to_draft(queued).unwrap().unwrap();
        draft.markdown = "Changed".into();
        rimu.save_draft(Some(taken.draft_id), draft.clone()).unwrap();
        let version = rimu.core.store().draft_version(rimu_store::DraftId(taken.draft_id)).unwrap().unwrap();
        assert!(version.sent_copies.is_empty());
        assert_eq!(rimu.load_draft(taken.draft_id).unwrap(), draft);
    }

    /// The draft of a removed account's unsent message has the original.
    #[test]
    fn the_original_stays_when_the_account_is_removed() {
        let dir = tempfile::tempdir().unwrap();
        let (rimu, _, mut draft) = fixture(dir.path());
        draft.attachments = vec![file("a.png", None, true)];
        rimu.send(as_sent(&draft), None, 600).unwrap();
        rimu.remove_account(draft.account_id, Vec::new(), Vec::new()).unwrap();
        drop(rimu);
        let left = open(dir.path()).left_drafts().unwrap();
        assert_eq!(left[0].draft.attachments, draft.attachments);
    }
}
