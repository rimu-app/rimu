//! Finding the folder a command means: always one of the message's own account.

use anyhow::{bail, Context};
use rimu_core::Core;
use rimu_store::{decode_mailbox_name, AccountId, Mailbox, MailboxId, MailboxRole};

/// Find the one folder of an account that a name, role or fragment refers to.
///
/// Inputs: the core, the account and the text typed. The closest kind of
/// match counts: the exact name, else the role ("spam" is the folder with
/// that role, whatever its name), else the name in another case, else a part
/// of the name. Returns the folder's id, or an error naming the account when
/// nothing matches or several folders match equally well.
pub fn find(core: &Core, account: AccountId, text: &str) -> anyhow::Result<MailboxId> {
    let store = core.store();
    let folders = store.mailboxes(account)?;
    let named = |folder: &Mailbox| decode_mailbox_name(&folder.name);
    let wanted = text.to_lowercase();
    let role = MailboxRole::named(text);
    let kinds: [&dyn Fn(&Mailbox) -> bool; 4] = [
        &|folder| folder.name == text || named(folder) == text,
        &|folder| role.is_some() && folder.role == role,
        &|folder| folder.name.to_lowercase() == wanted || named(folder).to_lowercase() == wanted,
        &|folder| folder.name.to_lowercase().contains(&wanted) || named(folder).to_lowercase().contains(&wanted),
    ];
    let matches: Vec<&Mailbox> = kinds
        .iter()
        .map(|is_match| folders.iter().filter(|folder| is_match(folder)).collect::<Vec<_>>())
        .find(|matches| !matches.is_empty())
        .unwrap_or_default();
    let email = store.account(account)?.email;
    match matches.as_slice() {
        [one] => Ok(one.id),
        [] => bail!("{email} has no folder {text:?}"),
        [_, _, ..] => {
            let names: Vec<String> = matches.into_iter().map(named).collect();
            bail!("{text:?} matches several folders of {email} ({}); give the whole name", names.join(", "))
        }
    }
}

/// Find the folder a message is in, as named with `--in`.
///
/// Inputs: the core, the message id and the text typed. Returns the
/// message's account and the folder's id, or an error when there is no such
/// message, the text names no one folder of its account ([`find`]), or the
/// message is not in that folder; the last says where it is.
pub fn holding(core: &Core, id: u64, text: &str) -> anyhow::Result<(AccountId, MailboxId)> {
    let store = core.store();
    let account = store.message_account(id).with_context(|| format!("no message has the id {id}"))?;
    let folder = find(core, account, text)?;
    let holding = store.mailboxes_of(id)?;
    if !holding.iter().any(|(mailbox, _)| *mailbox == folder) {
        let mut names = Vec::new();
        for (mailbox, _) in holding {
            names.push(format!("{:?}", decode_mailbox_name(&store.mailbox(mailbox)?.name)));
        }
        let email = store.account(account)?.email;
        let place = decode_mailbox_name(&store.mailbox(folder)?.name);
        if names.is_empty() {
            bail!("message {id} of {email} is in no folder on the server yet; run `rimu sync` first");
        }
        bail!("message {id} of {email} is not in {place:?}; say where it is with --in: {}", names.join(", "));
    }
    Ok((account, folder))
}

#[cfg(test)]
mod tests {
    use rimu_store::{Action, ActionKind, Flags, Location};

    use super::*;
    use crate::{mark, move_message, MarkKind};

    /// Two accounts with folders of the same names.
    struct Fixture {
        /// Keeps the data directory alive.
        _dir: tempfile::TempDir,
        /// The core.
        core: Core,
        /// Each account with its INBOX, Archive and Projects/Old.
        accounts: [(AccountId, [MailboxId; 3]); 2],
    }

    impl Fixture {
        /// Open a core with both accounts and no mail. Returns the fixture.
        fn new() -> Self {
            let dir = tempfile::tempdir().unwrap();
            let core = Core::open(dir.path()).unwrap();
            let accounts = ["one@rimu.example", "two@rimu.example"].map(|email| {
                let store = core.store();
                let account = store.add_account(email, "").unwrap();
                let add = |name: &str, role| store.upsert_mailbox(account, name, role).unwrap();
                let folders = [
                    add("INBOX", Some(MailboxRole::Inbox)),
                    add("Archive", Some(MailboxRole::Archive)),
                    add("Projects/Old", None),
                ];
                (account, folders)
            });
            Self { _dir: dir, core, accounts }
        }

        /// Store a message in a folder. Returns its id.
        fn mail(&self, mailbox: MailboxId, name: &str) -> u64 {
            let raw = format!("Message-ID: <{name}@x>\r\nFrom: a@x.example\r\nSubject: Invoice\r\n\r\nHi.\r\n");
            let location = Location { mailbox, uid: 1, flags: Flags::default(), modseq: None };
            self.core.ingest(&location, raw.as_bytes()).unwrap().doc_id
        }

        /// The changes queued for the servers, of both accounts.
        fn queued(&self) -> Vec<Action> {
            let due = |(account, _): &(AccountId, _)| self.core.store().due_actions(*account, i64::MAX).unwrap();
            self.accounts.iter().flat_map(due).collect()
        }
    }

    /// The walkthrough of `docs/command-line.md`: search, then act on the id printed.
    #[test]
    fn a_hit_in_the_second_account_is_changed_there() {
        let f = Fixture::new();
        let (account, [inbox, archive, _]) = f.accounts[1];
        let id = f.mail(inbox, "hit");
        while f.core.index_pending(10).unwrap() > 0 {}
        let found = f.core.search("in:inbox invoce", 20, 0).unwrap();
        assert_eq!(found.rows.iter().map(|row| row.summary.doc_id).collect::<Vec<_>>(), [id]);

        mark(&f.core, MarkKind::Read, id, "inbox").unwrap();
        move_message(&f.core, id, "archive", "inbox").unwrap();
        let queued = f.queued();
        assert!(queued.iter().all(|action| (action.account, action.mailbox, action.doc_id) == (account, inbox, id)));
        assert_eq!(
            queued.iter().map(|action| action.kind).collect::<Vec<_>>(),
            [ActionKind::SetFlags { add: Flags::SEEN, remove: Flags::default() }, ActionKind::Move { dest: archive }]
        );
    }

    #[test]
    fn a_message_outside_the_inbox_is_named_with_its_folder() {
        let f = Fixture::new();
        let (account, [inbox, archive, old]) = f.accounts[1];
        let id = f.mail(archive, "archived");
        let refused = mark(&f.core, MarkKind::Star, id, "inbox").unwrap_err().to_string();
        assert!(refused.contains("two@rimu.example") && refused.contains("--in: \"Archive\""), "{refused}");
        assert!(f.queued().is_empty());

        mark(&f.core, MarkKind::Star, id, "archive").unwrap();
        // By a name of its account, not the first account's folder of that name.
        move_message(&f.core, id, "old", "archive").unwrap();
        let queued = f.queued();
        assert!(queued.iter().all(|action| (action.account, action.mailbox) == (account, archive)));
        assert_eq!(queued[1].kind, ActionKind::Move { dest: old });
        assert_eq!(find(&f.core, account, "Inbox").unwrap(), inbox);
    }

    #[test]
    fn a_name_that_fits_several_folders_is_refused() {
        let f = Fixture::new();
        let (account, [_, archive, old]) = f.accounts[0];
        let add = |name: &str| f.core.store().upsert_mailbox(account, name, None).unwrap();
        let (projects, plain) = (add("Projects"), add("archive"));
        let refused = find(&f.core, account, "proj").unwrap_err().to_string();
        assert!(
            refused.contains("(Projects/Old, Projects)") || refused.contains("(Projects, Projects/Old)"),
            "{refused}"
        );
        assert_eq!(find(&f.core, account, "projects").unwrap(), projects, "a whole name is no fragment");
        assert_eq!(find(&f.core, account, "OLD").unwrap(), old);
        assert_eq!(find(&f.core, account, "Archive").unwrap(), archive);
        assert_eq!(find(&f.core, account, "archive").unwrap(), plain, "the exact name goes before the role");
        assert!(find(&f.core, account, "nowhere").unwrap_err().to_string().contains("one@rimu.example"));
        assert!(holding(&f.core, 99, "inbox").unwrap_err().to_string().contains("99"));
    }
}
