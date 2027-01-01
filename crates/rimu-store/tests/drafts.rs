//! Integration tests for saved drafts.

use rimu_store::{DraftAttachment, DraftContent, Store, StoreError};

/// A draft with one inline image.
fn content(account: rimu_store::AccountId, subject: &str) -> DraftContent {
    DraftContent {
        account,
        from: None,
        to: vec!["anna@example.com".into(), "bob@example.com".into()],
        cc: Vec::new(),
        bcc: vec!["boss@example.com".into()],
        subject: subject.into(),
        markdown: "Hello,\n\n![chart](cid:c1)\n".into(),
        in_reply_to: None,
        quoted: None,
        attachments: vec![DraftAttachment {
            filename: "chart.png".into(),
            mime: "image/png".into(),
            inline_cid: Some("c1".into()),
            reduce_file_size: false,
            data: vec![1, 2, 3],
        }],
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    }
}

/// Count regular files under `dir`, recursively.
fn files(dir: &std::path::Path) -> usize {
    std::fs::read_dir(dir)
        .map_or(0, |entries| entries.map(|e| e.unwrap().path()).map(|p| if p.is_dir() { files(&p) } else { 1 }).sum())
}

#[test]
fn a_quoted_original_is_saved_loaded_replaced_and_cleared() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let quoted = rimu_model::QuotedOriginal {
        html: "<div>Forwarded</div><table><tr><td>Hi</td></tr></table>".into(),
        text: "---------- Forwarded message ----------\nFrom: Anna\n\nHi\n".into(),
    };
    let forward = DraftContent { markdown: "\n\n".into(), quoted: Some(quoted.clone()), ..content(account, "Fwd: Hi") };
    let id = store.save_draft(None, &forward, 100).unwrap();
    assert_eq!(store.draft(id).unwrap().quoted, Some(quoted));
    // The list preview falls through to the original's text when nothing is typed.
    assert_eq!(store.drafts().unwrap()[0].preview, "---------- Forwarded message ---------- From: Anna Hi");

    let empty = rimu_model::QuotedOriginal { html: String::new(), text: String::new() };
    store.save_draft(Some(id), &DraftContent { quoted: Some(empty.clone()), ..forward.clone() }, 200).unwrap();
    assert_eq!(store.draft(id).unwrap().quoted, Some(empty), "an empty original is still an original");

    store.save_draft(Some(id), &DraftContent { quoted: None, ..forward }, 300).unwrap();
    assert_eq!(store.draft(id).unwrap().quoted, None);
    assert_eq!(store.drafts().unwrap()[0].preview, "");
}

#[test]
fn drafts_save_load_update_and_delete_with_their_attachments() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let blobs = dir.path().join("messages");

    let id = store.save_draft(None, &content(account, "First"), 100).unwrap();
    assert_eq!(store.draft(id).unwrap(), content(account, "First"));
    assert_eq!(files(&blobs), 1);

    // Saving again replaces the content; a removed attachment's bytes go away.
    let mut edited = content(account, "Edited");
    edited.attachments.clear();
    assert_eq!(store.save_draft(Some(id), &edited, 200).unwrap(), id);
    assert_eq!(store.draft(id).unwrap(), edited);
    assert_eq!(files(&blobs), 0);

    let other = store.save_draft(None, &content(account, "Second"), 150).unwrap();
    let list = store.drafts().unwrap();
    assert_eq!(
        list.iter().map(|d| (d.id, d.subject.as_str())).collect::<Vec<_>>(),
        vec![(id, "Edited"), (other, "Second")]
    );
    assert_eq!(list[1].preview, "Hello, ![chart](cid:c1)");
    assert_eq!(list[1].to.len(), 2);

    assert!(store.delete_draft(other).unwrap());
    assert!(!store.delete_draft(other).unwrap());
    assert_eq!(files(&blobs), 0);
    assert!(matches!(store.draft(other), Err(StoreError::NotFound(_))));
    assert!(matches!(store.save_draft(Some(other), &edited, 300), Err(StoreError::NotFound(_))));
}

#[test]
fn drafts_track_what_the_server_still_needs() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();

    let id = store.save_draft(None, &content(account, "First"), 100).unwrap();
    let pending = store.drafts_to_upload(account).unwrap();
    assert_eq!((pending.len(), pending[0].id), (1, id));
    assert!(pending[0].message_id.starts_with("rimu-draft-") && pending[0].message_id.ends_with("@example.com"));

    // An edit made while the upload was running keeps the draft marked, even within the same second.
    store.save_draft(Some(id), &content(account, "Second"), 100).unwrap();
    assert!(!store.mark_draft_uploaded(id, pending[0].revision).unwrap());
    let again = store.drafts_to_upload(account).unwrap();
    assert!(again[0].revision > pending[0].revision);
    assert_eq!(again[0].message_id, pending[0].message_id, "the id is stable");
    assert!(store.mark_draft_uploaded(id, again[0].revision).unwrap());
    assert!(store.drafts_to_upload(account).unwrap().is_empty());

    // Discarding (or sending) leaves a tombstone until the server copy is removed.
    store.delete_draft(id).unwrap();
    assert_eq!(store.draft_tombstones(account).unwrap(), vec![pending[0].message_id.clone()]);
    store.clear_draft_tombstone(account, &pending[0].message_id).unwrap();
    assert!(store.draft_tombstones(account).unwrap().is_empty());
}

#[test]
fn moving_a_draft_to_another_account_leaves_a_tombstone_on_the_old_one() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let first = store.add_account("me@example.com", "Me").unwrap();
    let second = store.add_account("other@example.com", "Other").unwrap();

    let id = store.save_draft(None, &content(first, "Plan"), 100).unwrap();
    let message_id = store.drafts_to_upload(first).unwrap()[0].message_id.clone();
    store.save_draft(Some(id), &content(second, "Plan"), 200).unwrap();
    assert_eq!(store.draft_tombstones(first).unwrap(), vec![message_id.clone()]);
    assert!(store.draft_tombstones(second).unwrap().is_empty());
    assert!(store.drafts_to_upload(first).unwrap().is_empty());
    assert_eq!(store.drafts_to_upload(second).unwrap()[0].message_id, message_id, "uploaded under the same id");

    // Saving again on the same account adds nothing.
    store.save_draft(Some(id), &content(second, "Plan B"), 300).unwrap();
    assert!(store.draft_tombstones(second).unwrap().is_empty());

    // Moving back cancels the old account's tombstone: its copy is replaced by the next upload.
    store.save_draft(Some(id), &content(first, "Plan C"), 400).unwrap();
    assert!(store.draft_tombstones(first).unwrap().is_empty());
    assert_eq!(store.draft_tombstones(second).unwrap(), vec![message_id.clone()]);
    assert_eq!(store.drafts_to_upload(first).unwrap().len(), 1);
}

#[test]
fn the_signature_choice_is_saved_loaded_changed_and_cleared() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let base = content(account, "Choice");
    let id = store.save_draft(None, &base, 100).unwrap();
    assert_eq!(store.draft(id).unwrap().adds_signature, None);
    for choice in [Some(true), Some(false), None, Some(false)] {
        store.save_draft(Some(id), &DraftContent { adds_signature: choice, ..base.clone() }, 200).unwrap();
        assert_eq!(store.draft(id).unwrap().adds_signature, choice);
        let (uploaded, _revision) = store.draft_to_upload(id, account).unwrap().expect("the draft");
        assert_eq!(uploaded.adds_signature, choice);
    }
}

/// Each attachment keeps its own "reduce file size" choice through saving,
/// and a later save of the same draft can change it.
#[test]
fn the_reduce_file_size_choice_of_each_attachment_is_saved_and_changed() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let file = |name: &str, reduce_file_size: bool| DraftAttachment {
        filename: name.into(),
        mime: "image/png".into(),
        inline_cid: None,
        reduce_file_size,
        data: name.as_bytes().to_vec(),
    };
    let first =
        DraftContent { attachments: vec![file("a.png", true), file("b.png", false)], ..content(account, "Photos") };
    let id = store.save_draft(None, &first, 100).unwrap();
    assert_eq!(store.draft(id).unwrap(), first);
    let swapped = DraftContent { attachments: vec![file("a.png", false), file("b.png", true)], ..first.clone() };
    store.save_draft(Some(id), &swapped, 200).unwrap();
    assert_eq!(store.draft(id).unwrap(), swapped);
}
