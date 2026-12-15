//! The missing-attachment check: whether a draft says a file is attached.
//!
//! Only the user's own words are read: the draft's Markdown without quoted
//! mail, attribution lines, the signature, a forwarded message's header and
//! what follows it, link targets, image references and addresses
//! (`own_text.rs`), and the subject of new mail (a reply's or forward's
//! subject is the other person's, `subject.rs`). The words are listed per
//! language in `words.rs` and found whole, letter case ignored, by
//! `matcher.rs`. Everything is pure and linear in the draft's length, so the
//! app can run it after each pause in typing.

mod matcher;
mod own_text;
mod subject;
mod words;

#[cfg(test)]
mod tests;

/// Find a word or phrase in a draft that says a file is attached.
///
/// Inputs: the subject, the body in Markdown as the editor holds it, and the
/// sending account's signature as the editor wrote it into the body (without
/// its `-- ` line; `None` or empty when there is none). The body's own text
/// is searched first, then the subject, unless the subject starts with a
/// reply or forward prefix. Returns the earliest word or phrase found, the
/// longest one at that place, exactly as the user wrote it ("Attached",
/// "во вложении", "pièce jointe"); `None` when there is none.
pub fn attachment_mention(subject: &str, markdown: &str, signature: Option<&str>) -> Option<String> {
    let body = own_text::own_text(markdown, signature);
    if let Some(found) = matcher::find_first(markdown, &body) {
        return Some(markdown[found].to_string());
    }
    if subject::is_reply_or_forward(subject) {
        return None;
    }
    matcher::find_first(subject, &own_text::plain_text(subject)).map(|found| subject[found].to_string())
}

/// The text the user wrote in a draft, without what the program put there.
///
/// Inputs: the body in Markdown as the editor holds it and the sending
/// account's signature as the editor wrote it into the body (without its
/// `-- ` line; `None` or empty when there is none). Quoted mail, the line
/// that introduces it, the signature and a forwarded message are left out by
/// the same rules as [`attachment_mention`]; the rest keeps its Markdown.
/// Returns the user's lines joined with `\n`, without empty lines at either
/// end; empty when there are none.
pub fn own_markdown(markdown: &str, signature: Option<&str>) -> String {
    own_text::own_lines(markdown, signature)
}
