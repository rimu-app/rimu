//! Integration tests for saved drafts.

use shide_store::{DraftAttachment, DraftContent, Store, StoreError};

/// A draft with one inline image.
fn content(account: shide_store::AccountId, subject: &str) -> DraftContent {
    DraftContent {
        account,
        to: vec!["anna@example.com".into(), "bob@example.com".into()],
        cc: Vec::new(),
        bcc: vec!["boss@example.com".into()],
        subject: subject.into(),
        markdown: "Hello,\n\n![chart](cid:c1)\n".into(),
        in_reply_to: None,
        attachments: vec![DraftAttachment {
            filename: "chart.png".into(),
            mime: "image/png".into(),
            inline_cid: Some("c1".into()),
            data: vec![1, 2, 3],
        }],
    }
}

/// Count regular files under `dir`, recursively.
fn files(dir: &std::path::Path) -> usize {
    std::fs::read_dir(dir)
        .map_or(0, |entries| entries.map(|e| e.unwrap().path()).map(|p| if p.is_dir() { files(&p) } else { 1 }).sum())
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
