//! Copying mail as Markdown: one message, or a whole conversation with a
//! heading for each.
//!
//! The lines above each mail are written here, its text by
//! `rimu_render::CopiedText`, as the reading view shows it: what is folded
//! there is left out. A conversation keeps a folded message that is nowhere
//! else in it. `Bcc` is never read. An encrypted message is copied as it
//! reads when it was opened; for one that was not, a line says so.

use rimu_mime::{display_body, inline_part_digest, no_extract, parse_message, DisplayBody};
use rimu_model::{Address, DocId, ParsedAttachment};
use rimu_render::{
    header_heading, header_item, header_people, missing_quotes, translate_plain_text, CopiedText, CopyOptions,
    FragmentTranslator, HeaderPerson, Layout, MatchFinder, OpenQuotes, ShownMail,
};
use rimu_search::Highlighter;

use crate::encrypted_mail::EncryptionStatus;
use crate::error::{CoreError, Result};
use crate::read::{is_forward_subject, MessageDetails};
use crate::Core;

/// The heading of mail without a subject.
const NO_SUBJECT: &str = "(no subject)";

/// The heading of a message in a conversation that names no sender.
const NO_SENDER: &str = "(no sender)";

/// What stands for the text of an encrypted message that was not opened.
const NOT_OPENED: &str = "This message is encrypted and was not opened.";

/// The name of an attached file that has none.
const UNTITLED: &str = "Untitled";

/// A message of the conversation that text is copied from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CopiedMessage {
    /// The message.
    pub doc_id: DocId,
    /// Its date as the text names it; empty when it has none.
    pub date: String,
    /// The name of its language, when it is shown translated.
    pub translated_from: Option<String>,
    /// How it is shown.
    pub shown: ShownMessage,
}

/// How the reading view shows a message, which decides what is folded.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ShownMessage {
    /// Its layout.
    pub layout: Layout,
    /// Whether the reader asked for its remote content.
    pub load_once: bool,
    /// The words of the search that are marked in it.
    pub terms: Vec<String>,
    /// The folded quotes that are open.
    pub open: OpenQuotes,
}

impl Default for ShownMessage {
    /// A message as sent, with its remote content blocked and its quotes closed.
    fn default() -> ShownMessage {
        ShownMessage { layout: Layout::AsSent, load_once: false, terms: Vec::new(), open: OpenQuotes::Levels(0) }
    }
}

/// What is copied of a conversation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CopyScope {
    /// One of its messages.
    Message(DocId),
    /// All of them.
    Conversation {
        /// The subject above the conversation, as shown.
        subject: String,
    },
}

/// Mail as Markdown.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CopiedMarkdown {
    /// The text, ending with a line feed.
    pub markdown: String,
    /// How many messages it covers.
    pub messages: usize,
    /// How many of them are encrypted and were not opened.
    pub encrypted: usize,
}

/// Translates fragments of the message at an index of the conversation, as
/// [`FragmentTranslator`] does.
pub type MessageTranslator<'a> = dyn Fn(usize, &[&str]) -> Vec<String> + 'a;

/// A message read for copying.
struct ReadMessage {
    /// Its people, subject and attachments.
    details: MessageDetails,
    /// Its text; `None` when it is encrypted and was not opened.
    text: Option<CopiedText>,
    /// The file names of its inline images, by content id.
    images: Vec<(String, String)>,
}

impl Core {
    /// One message or a whole conversation as Markdown.
    ///
    /// Inputs: the messages of the conversation, oldest first (for one
    /// message that one is enough), what is copied of it, and the translator
    /// for the messages shown translated.
    /// Returns the text and what is in it, [`CoreError::NotAMessage`] when
    /// the message to copy is not among them or does not parse, and the
    /// not-found error of [`Core::raw_message`] for one that is gone.
    pub fn copied_markdown(
        &self,
        messages: &[CopiedMessage],
        scope: &CopyScope,
        translate: &MessageTranslator<'_>,
    ) -> Result<CopiedMarkdown> {
        let copied: Vec<usize> = match scope {
            CopyScope::Message(doc_id) => {
                vec![messages.iter().position(|message| message.doc_id == *doc_id).ok_or(CoreError::NotAMessage)?]
            }
            CopyScope::Conversation { .. } => (0..messages.len()).collect(),
        };
        let read: Vec<ReadMessage> = copied
            .iter()
            .map(|&index| self.read_for_copying(&messages[index], &|fragments| translate(index, fragments)))
            .collect::<Result<_>>()?;
        let mut kept: Vec<Vec<usize>> = vec![Vec::new(); read.len()];
        match scope {
            // What is folded on screen is not part of one message.
            CopyScope::Message(_) => {}
            CopyScope::Conversation { .. } => {
                let (places, texts): (Vec<usize>, Vec<&CopiedText>) =
                    read.iter().enumerate().filter_map(|(at, one)| one.text.as_ref().map(|text| (at, text))).unzip();
                for (at, quotes) in places.into_iter().zip(missing_quotes(&texts)) {
                    kept[at] = quotes;
                }
            }
        }
        let mut blocks: Vec<String> = Vec::new();
        if let CopyScope::Conversation { subject } = scope {
            blocks.push(header_heading(1, or(subject, NO_SUBJECT)));
        }
        for ((&index, one), kept) in copied.iter().zip(&read).zip(&kept) {
            let (message, details) = (&messages[index], &one.details);
            let translate = |fragments: &[&str]| translate(index, fragments);
            let translate: Option<&FragmentTranslator<'_>> = match message.translated_from {
                Some(_) => Some(&translate),
                None => None,
            };
            let heading_shift = match scope {
                CopyScope::Message(_) => {
                    let subject = match translate {
                        Some(translate) => translate_plain_text(&details.subject, translate),
                        None => details.subject.clone(),
                    };
                    blocks.push(header_heading(1, or(&subject, NO_SUBJECT)));
                    1
                }
                CopyScope::Conversation { .. } => {
                    let sender = details.from.first().map(shown_name).unwrap_or_default();
                    let parts = [or(sender, NO_SENDER), message.date.as_str()];
                    let parts: Vec<&str> = parts.into_iter().filter(|part| !part.is_empty()).collect();
                    blocks.push(header_heading(2, &parts.join(", ")));
                    2
                }
            };
            blocks.extend(header_list(details, message, scope));
            let image_name = |id: &str| {
                one.images.iter().find(|(image, _)| image.eq_ignore_ascii_case(id)).map(|(_, name)| name.clone())
            };
            blocks.push(match &one.text {
                Some(text) => text.to_markdown(kept, &CopyOptions { heading_shift, image_name: &image_name }),
                None => NOT_OPENED.to_string(),
            });
        }
        blocks.retain(|block| !block.is_empty());
        Ok(CopiedMarkdown {
            markdown: blocks.join("\n\n") + "\n",
            messages: copied.len(),
            encrypted: read.iter().filter(|one| one.text.is_none()).count(),
        })
    }

    /// Reads a message for copying.
    ///
    /// Inputs: a stored or file message, and the translator, which is used
    /// when the message is shown translated.
    fn read_for_copying(&self, message: &CopiedMessage, translate: &FragmentTranslator<'_>) -> Result<ReadMessage> {
        let (doc_id, shown) = (message.doc_id, &message.shown);
        let details = self.message_details(doc_id)?;
        let is_open = match self.encryption_status(doc_id)? {
            None | Some(EncryptionStatus::OpenedPgp { .. } | EncryptionStatus::OpenedSmime { .. }) => true,
            Some(EncryptionStatus::NoKey { .. } | EncryptionStatus::Damaged) => false,
        };
        if !is_open {
            return Ok(ReadMessage { details, text: None, images: Vec::new() });
        }
        let raw = self.readable_message(doc_id)?;
        let highlighter = Highlighter::from_term_list(&shown.terms);
        let find = |text: &str| highlighter.ranges(text);
        let matches: Option<&MatchFinder<'_>> = if highlighter.is_empty() { None } else { Some(&find) };
        let shown = ShownMail {
            is_forward: is_forward_subject(&details.subject),
            layout: shown.layout,
            remote_content: self.remote_shown(doc_id, &raw, shown.load_once)?.state.content(),
            matches,
            translate: message.translated_from.as_ref().map(|_| translate),
            open: shown.open.clone(),
            image_digest: &|id| inline_part_digest(&raw, id),
        };
        let text = match display_body(&raw) {
            Some(DisplayBody::Html(html)) => CopiedText::from_html(&html, &self.tracker_lists().current().0, &shown),
            Some(DisplayBody::Text(text)) => CopiedText::from_plain_text(&text, &shown),
            None => CopiedText::from_plain_text("", &shown),
        };
        let parts = parse_message(&raw, &no_extract).ok_or(CoreError::NotAMessage)?.attachments;
        let images = parts.into_iter().filter_map(|part| Some((part.content_id?, part.filename?))).collect();
        Ok(ReadMessage { details, text: Some(text), images })
    }
}

/// A text, or what stands for it when it is blank.
fn or<'a>(text: &'a str, fallback: &'a str) -> &'a str {
    if text.trim().is_empty() {
        fallback
    } else {
        text
    }
}

/// The name of a person, or the address without one.
fn shown_name(person: &Address) -> &str {
    let name = person.name.as_deref().unwrap_or_default();
    or(name, person.email.as_deref().unwrap_or_default())
}

/// The list of header lines above a message.
///
/// Inputs: its details, the message as asked for, and what is copied: in a
/// conversation the heading has the sender's name and the date, so the list
/// has only the address. Returns the lines, or `None` when there are none.
fn header_list(details: &MessageDetails, message: &CopiedMessage, scope: &CopyScope) -> Option<String> {
    let person = |person: &'_ Address, has_name: bool| -> (String, String) {
        let name = if has_name { person.name.clone().unwrap_or_default() } else { String::new() };
        (name, person.email.clone().unwrap_or_default())
    };
    let people = |field: &str, list: &[Address], has_names: bool| {
        let list: Vec<(String, String)> = list
            .iter()
            .map(|one| person(one, has_names))
            .filter(|(name, address)| !name.trim().is_empty() || !address.trim().is_empty())
            .collect();
        let list: Vec<HeaderPerson<'_>> = list.iter().map(|(name, address)| HeaderPerson { name, address }).collect();
        (!list.is_empty()).then(|| header_people(field, &list))
    };
    let (has_names, date) = match scope {
        CopyScope::Message(_) => (true, message.date.as_str()),
        CopyScope::Conversation { .. } => (false, ""),
    };
    let files: Vec<String> = details.attachments.iter().map(attached_file).collect();
    let lines: Vec<String> = [
        people("From", &details.from, has_names),
        people("To", &details.to, true),
        people("Cc", &details.cc, true),
        (!date.is_empty()).then(|| header_item(&format!("Date: {date}"))),
        (!files.is_empty()).then(|| header_item(&format!("Attachments: {}", files.join(", ")))),
        message.translated_from.as_ref().map(|language| header_item(&format!("Translated from {language}"))),
    ]
    .into_iter()
    .flatten()
    .collect();
    (!lines.is_empty()).then(|| lines.join("\n"))
}

/// An attached file as its name and size: `plan.pdf (1.2 MB)`.
fn attached_file(file: &ParsedAttachment) -> String {
    format!("{} ({})", or(file.filename.as_deref().unwrap_or_default(), UNTITLED), file_size(file.size))
}

/// A size as the Finder writes it: `512 bytes`, `48 KB`, `1.2 MB`, `3.45 GB`.
///
/// Input: the number of bytes. A thousand of each make the next unit.
fn file_size(bytes: u64) -> String {
    if bytes < 1_000 {
        return format!("{bytes} {}", if bytes == 1 { "byte" } else { "bytes" });
    }
    let units = [("KB", 1e3, 0), ("MB", 1e6, 1), ("GB", 1e9, 2)];
    let written = units.map(|(unit, size, digits)| (unit, format!("{:.digits$}", bytes as f64 / size)));
    let fits = |text: &String| text.parse::<f64>().is_ok_and(|number| number < 1_000.0);
    let (unit, number) = written.iter().find(|(_, number)| fits(number)).unwrap_or(&written[2]);
    let number = if number.contains('.') { number.trim_end_matches('0').trim_end_matches('.') } else { number };
    format!("{number} {unit}")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sizes_are_written_as_the_finder_does() {
        let sizes = [
            (0, "0 bytes"),
            (1, "1 byte"),
            (999, "999 bytes"),
            (1_000, "1 KB"),
            (48_200, "48 KB"),
            (999_400, "999 KB"),
            (999_900, "1 MB"),
            (1_240_000, "1.2 MB"),
            (100_000_000, "100 MB"),
            (3_450_000_000, "3.45 GB"),
        ];
        for (bytes, wanted) in sizes {
            assert_eq!(file_size(bytes), wanted);
        }
    }
}
