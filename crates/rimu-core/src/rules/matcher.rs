//! Deciding whether a message meets a rule's conditions.
//!
//! Matching is a plain substring test that ignores letter case: no stemming,
//! no typo tolerance, nothing from the search index. Everything here is a
//! pure function over [`MessageFacts`], so it is the same whether the facts
//! come from the store's rows or from the parsed message.

use rimu_model::Address;
use rimu_store::{MatchMode, RuleCondition, RuleField, RuleTest};

/// What the conditions can ask about one message.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct MessageFacts {
    /// The sender: the first `From` address, as lists show it.
    pub(crate) from: Option<Address>,
    /// The subject.
    pub(crate) subject: String,
    /// Whether the message has an attachment (inline images do not count).
    pub(crate) has_attachment: bool,
    /// The attachments' file names.
    pub(crate) attachment_names: Vec<String>,
    /// The `To` and `Cc` recipients. Read from the raw message: empty until
    /// that was parsed.
    pub(crate) recipients: Vec<Address>,
    /// The body as plain text. Read from the raw message like `recipients`.
    pub(crate) body: String,
}

/// Whether a field can only be read from the parsed raw message, which costs
/// a file read and a parse; the other fields are in the store's rows.
///
/// Input: the field. Returns true for the recipients and the body.
pub(crate) fn needs_raw(field: RuleField) -> bool {
    match field {
        RuleField::ToOrCc | RuleField::Body => true,
        RuleField::From | RuleField::Subject | RuleField::AttachmentName | RuleField::HasAttachment => false,
    }
}

/// Whether a field is of what the message says, which its row may not know
/// (`rimu_store::InboxMessage::is_unknown`).
///
/// Input: the field. Returns false for the sender alone, which the row has
/// from the message in any case.
pub(crate) fn is_of_content(field: RuleField) -> bool {
    match field {
        RuleField::From => false,
        RuleField::ToOrCc
        | RuleField::Subject
        | RuleField::Body
        | RuleField::AttachmentName
        | RuleField::HasAttachment => true,
    }
}

/// Whether a message meets one condition.
///
/// Inputs: the condition and the message's facts. "Contains" holds when the
/// text occurs in any value of the field (for an address: in its name or in
/// the address itself), "does not contain" when it occurs in none, "is" when
/// an address equals the text; all ignoring letter case. A test the field
/// does not have never holds. Returns whether it holds.
pub(crate) fn condition_holds(condition: &RuleCondition, facts: &MessageFacts) -> bool {
    let (test, text) = (condition.test, condition.text.as_str());
    match condition.field {
        RuleField::From => address_test(test, text, facts.from.as_slice()),
        RuleField::ToOrCc => address_test(test, text, &facts.recipients),
        RuleField::Subject => text_test(test, text, &[facts.subject.as_str()]),
        RuleField::Body => text_test(test, text, &[facts.body.as_str()]),
        RuleField::AttachmentName => {
            text_test(test, text, &facts.attachment_names.iter().map(String::as_str).collect::<Vec<_>>())
        }
        RuleField::HasAttachment => match test {
            RuleTest::Yes => facts.has_attachment,
            RuleTest::No => !facts.has_attachment,
            RuleTest::Contains | RuleTest::DoesNotContain | RuleTest::Is => false,
        },
    }
}

/// Whether a message meets a rule's conditions.
///
/// Inputs: the mode, the conditions and the facts, with the recipients and
/// the body filled in if a condition asks for them. Returns true when all
/// conditions hold ([`MatchMode::All`]) or at least one ([`MatchMode::Any`]).
pub(crate) fn matches(mode: MatchMode, conditions: &[RuleCondition], facts: &MessageFacts) -> bool {
    match mode {
        MatchMode::All => conditions.iter().all(|condition| condition_holds(condition, facts)),
        MatchMode::Any => conditions.iter().any(|condition| condition_holds(condition, facts)),
    }
}

/// Decide a match from the store's rows alone, when that is already enough.
///
/// Inputs: the mode, the conditions, facts without recipients and body, and
/// whether the row does not know the subject and the attachments
/// ([`is_of_content`]).
/// Only the conditions on fields the rows hold are tried. Returns the answer
/// when those settle it (one of them fails under "all", one holds under
/// "any", or there are no other conditions), and `None` when it takes the
/// message itself to know.
pub(crate) fn verdict_from_rows(
    mode: MatchMode,
    conditions: &[RuleCondition],
    facts: &MessageFacts,
    is_unknown: bool,
) -> Option<bool> {
    let in_row = |condition: &&RuleCondition| {
        !needs_raw(condition.field) && !(is_unknown && is_of_content(condition.field))
    };
    let mut in_rows = conditions.iter().filter(in_row);
    let all_in_rows = conditions.iter().all(|condition| in_row(&condition));
    match mode {
        MatchMode::All => {
            if !in_rows.all(|condition| condition_holds(condition, facts)) {
                Some(false)
            } else {
                all_in_rows.then_some(true)
            }
        }
        MatchMode::Any => {
            if in_rows.any(|condition| condition_holds(condition, facts)) {
                Some(true)
            } else {
                all_in_rows.then_some(false)
            }
        }
    }
}

/// Lower-case a text for comparing, the Unicode way ("Ärger" and "ÄRGER"
/// compare equal).
fn folded(text: &str) -> String {
    text.to_lowercase()
}

/// Put a text field to a test.
///
/// Inputs: the test, the text looked for and the field's values (one for a
/// subject, several for attachment names). Returns whether the test holds;
/// "is" and the yes/no tests, which text fields do not have, never hold.
fn text_test(test: RuleTest, text: &str, values: &[&str]) -> bool {
    let needle = folded(text);
    let occurs = || values.iter().any(|value| folded(value).contains(&needle));
    match test {
        RuleTest::Contains => occurs(),
        RuleTest::DoesNotContain => !occurs(),
        RuleTest::Is | RuleTest::Yes | RuleTest::No => false,
    }
}

/// Put an address field to a test.
///
/// Inputs: the test, the text looked for and the field's addresses.
/// "Contains" looks in display names and addresses; "is" compares the whole
/// address only, ignoring letter case and surrounding spaces. Returns
/// whether the test holds; the yes/no tests never do.
fn address_test(test: RuleTest, text: &str, addresses: &[Address]) -> bool {
    let needle = folded(text);
    let occurs = || {
        addresses.iter().any(|address| {
            [address.name.as_deref(), address.email.as_deref()]
                .into_iter()
                .flatten()
                .any(|value| folded(value).contains(&needle))
        })
    };
    match test {
        RuleTest::Contains => occurs(),
        RuleTest::DoesNotContain => !occurs(),
        RuleTest::Is => {
            let wanted = folded(text.trim());
            addresses.iter().filter_map(|address| address.email.as_deref()).any(|email| folded(email.trim()) == wanted)
        }
        RuleTest::Yes | RuleTest::No => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Build an address.
    fn address(name: &str, email: &str) -> Address {
        Address { name: (!name.is_empty()).then(|| name.to_string()), email: Some(email.to_string()) }
    }

    /// Build a condition.
    fn condition(field: RuleField, test: RuleTest, text: &str) -> RuleCondition {
        RuleCondition { field, test, text: text.to_string() }
    }

    /// A message from GitHub to two people, with a body and two files.
    fn facts() -> MessageFacts {
        MessageFacts {
            from: Some(address("GitHub Notifications", "noreply@github.com")),
            subject: "[rimu] Fix the Ärger in sync".into(),
            has_attachment: true,
            attachment_names: vec!["Report-2026.PDF".into(), "notes.txt".into()],
            recipients: vec![address("Gleb", "gleb@example.com"), address("", "Team@Example.com")],
            body: "Please review the pull request.".into(),
        }
    }

    /// A text that occurs in a field of [`facts`], in another letter case.
    fn present(field: RuleField) -> &'static str {
        match field {
            RuleField::From => "GITHUB notif",
            RuleField::ToOrCc => "team@example",
            RuleField::Subject => "ärger IN",
            RuleField::Body => "PULL request",
            RuleField::AttachmentName => "report-2026.pdf",
            RuleField::HasAttachment => "",
        }
    }

    #[test]
    fn every_field_passes_each_of_its_tests_and_fails_the_opposite() {
        let facts = facts();
        for field in RuleField::ALL {
            for test in RuleTest::ALL {
                let allowed = field.tests().contains(&test);
                let (hit, miss) = match test {
                    RuleTest::Contains => (present(field), "zebra"),
                    RuleTest::DoesNotContain => ("zebra", present(field)),
                    RuleTest::Is => match field {
                        RuleField::From => ("NoReply@GitHub.com ", "noreply@github"),
                        RuleField::ToOrCc => ("team@example.com", "Gleb"),
                        RuleField::Subject | RuleField::Body | RuleField::AttachmentName | RuleField::HasAttachment => {
                            ("x", "x")
                        }
                    },
                    RuleTest::Yes | RuleTest::No => ("", ""),
                };
                let holds = condition_holds(&condition(field, test, hit), &facts);
                let expected = match test {
                    RuleTest::Contains | RuleTest::DoesNotContain | RuleTest::Is | RuleTest::Yes => allowed,
                    RuleTest::No => false,
                };
                assert_eq!(holds, expected, "{field:?} {test:?} {hit:?}");
                if allowed && test.takes_text() {
                    assert!(!condition_holds(&condition(field, test, miss), &facts), "{field:?} {test:?} {miss:?}");
                }
            }
        }
        let bare = MessageFacts::default();
        assert!(condition_holds(&condition(RuleField::HasAttachment, RuleTest::No, ""), &bare));
        assert!(!condition_holds(&condition(RuleField::HasAttachment, RuleTest::Yes, ""), &bare));
    }

    #[test]
    fn matching_is_a_plain_substring_test_without_stemming() {
        let facts = facts();
        let subject = |text: &str| condition_holds(&condition(RuleField::Subject, RuleTest::Contains, text), &facts);
        assert!(subject("rge"), "the middle of a word");
        assert!(subject("ÄRGER"), "Unicode letter case");
        assert!(!subject("fixes"), "another form of a word in the subject");
        assert!(!subject("arger"), "accents are not folded");
        assert!(!subject("synk"), "no typo tolerance");
    }

    #[test]
    fn addresses_match_by_name_or_address_and_is_by_the_whole_address() {
        let facts = facts();
        let holds = |field, test, text: &str| condition_holds(&condition(field, test, text), &facts);
        assert!(holds(RuleField::From, RuleTest::Contains, "notifications"));
        assert!(holds(RuleField::From, RuleTest::Contains, "@github.com"));
        assert!(!holds(RuleField::From, RuleTest::Is, "GitHub Notifications"), "is compares the address only");
        assert!(holds(RuleField::ToOrCc, RuleTest::Contains, "gleb"), "any recipient is enough");
        assert!(!holds(RuleField::ToOrCc, RuleTest::DoesNotContain, "gleb"), "no recipient may contain it");
        assert!(holds(RuleField::ToOrCc, RuleTest::DoesNotContain, "anna"));
        assert!(holds(RuleField::ToOrCc, RuleTest::Is, "TEAM@example.com"));
        assert!(!holds(RuleField::ToOrCc, RuleTest::Is, "team@example"));
        // Nobody to look at: nothing is contained.
        let nobody = MessageFacts::default();
        assert!(!condition_holds(&condition(RuleField::From, RuleTest::Contains, "a"), &nobody));
        assert!(condition_holds(&condition(RuleField::From, RuleTest::DoesNotContain, "a"), &nobody));
        assert!(condition_holds(&condition(RuleField::AttachmentName, RuleTest::DoesNotContain, "pdf"), &nobody));
    }

    #[test]
    fn all_needs_every_condition_and_any_needs_one() {
        let facts = facts();
        let yes = condition(RuleField::Subject, RuleTest::Contains, "rimu");
        let no = condition(RuleField::Body, RuleTest::Contains, "zebra");
        for mode in MatchMode::ALL {
            let expected = |both: bool, one: bool, none: bool| match mode {
                MatchMode::All => (both, false, false),
                MatchMode::Any => (both, one, none),
            };
            let found = (
                matches(mode, &[yes.clone(), yes.clone()], &facts),
                matches(mode, &[yes.clone(), no.clone()], &facts),
                matches(mode, &[no.clone(), no.clone()], &facts),
            );
            assert_eq!(found, expected(true, true, false), "{mode:?}");
        }
    }

    #[test]
    fn the_rows_settle_a_match_whenever_they_can() {
        // Facts as the rows give them: no recipients, no body.
        let rows = MessageFacts { recipients: Vec::new(), body: String::new(), ..facts() };
        let row_yes = condition(RuleField::Subject, RuleTest::Contains, "rimu");
        let row_no = condition(RuleField::From, RuleTest::Contains, "zebra");
        let raw = condition(RuleField::Body, RuleTest::Contains, "review");
        for field in RuleField::ALL {
            let alone = [condition(field, field.tests()[0], present(field))];
            for mode in MatchMode::ALL {
                let verdict = verdict_from_rows(mode, &alone, &rows, false);
                assert_eq!(verdict.is_none(), needs_raw(field), "{field:?} {mode:?}");
                if let Some(verdict) = verdict {
                    assert_eq!(verdict, matches(mode, &alone, &facts()), "{field:?} {mode:?}");
                }
                let unknown = verdict_from_rows(mode, &alone, &rows, true);
                assert_eq!(unknown.is_none(), field != RuleField::From, "{field:?} {mode:?}");
            }
        }
        let verdict = |mode, conditions: &[RuleCondition]| verdict_from_rows(mode, conditions, &rows, false);
        assert_eq!(verdict(MatchMode::All, &[row_no.clone(), raw.clone()]), Some(false), "no need to read the body");
        assert_eq!(verdict(MatchMode::All, &[row_yes.clone(), raw.clone()]), None);
        assert_eq!(verdict(MatchMode::All, &[row_yes.clone(), row_yes.clone()]), Some(true));
        assert_eq!(verdict(MatchMode::Any, &[row_yes.clone(), raw.clone()]), Some(true), "no need to read the body");
        assert_eq!(verdict(MatchMode::Any, &[row_no.clone(), raw.clone()]), None);
        assert_eq!(verdict(MatchMode::Any, &[row_no.clone(), row_no]), Some(false));
        assert_eq!(verdict(MatchMode::Any, std::slice::from_ref(&raw)), None);
    }
}
