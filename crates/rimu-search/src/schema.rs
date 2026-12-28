//! Tantivy schema, analyzer and the conversion of an [`IndexDoc`] into a
//! Tantivy document.
//!
//! One Tantivy document is written per message and never rewritten. It holds
//! only immutable content; mailboxes and flags live in the store.

use rimu_model::{Address, IndexAttachment, IndexDoc};
use tantivy::schema::{
    Field, IndexRecordOption, Schema, TextFieldIndexing, TextOptions, FAST, INDEXED, STORED, STRING,
};
use tantivy::tokenizer::{AsciiFoldingFilter, LowerCaser, RemoveLongFilter, TextAnalyzer};
use tantivy::{Index, TantivyDocument};

use crate::words::WordTokenizer;

/// Name of the analyzer used by every text field.
///
/// It is the version of the way text is cut into terms: the name is written
/// into the schema of every index on disk, and an index whose stored schema
/// differs from the current one is wiped and rebuilt (see
/// `SearchIndex::open`). Raise the number whenever [`analyzer`] gives other
/// terms for the same text, and only then.
pub const ANALYZER: &str = "words-2";

/// Name of the `doc_id` field (also used by fast-field collectors).
pub const DOC_ID_FIELD: &str = "doc_id";

/// Name of the `date` field (also used by fast-field collectors).
pub const DATE_FIELD: &str = "date";

/// Maximum characters of body text indexed per message.
pub const MAX_BODY_CHARS: usize = 100_000;

/// Maximum characters of extracted attachment text indexed per message,
/// across all attachments. Bounds index-writer memory for mails with many
/// PDFs.
pub const MAX_ATTACHMENT_TEXT_CHARS: usize = 200_000;

/// Handles to all fields of the index.
#[derive(Debug, Clone)]
pub struct Fields {
    /// Store id of the message (indexed for deletes, fast for filtering).
    pub doc_id: Field,
    /// Owning account, verbatim (matched by `account:`).
    pub account: Field,
    /// `Date` header as Unix seconds, `0` when unknown.
    pub date: Field,
    /// `1` when the message has any file, also one its text shows. Nothing
    /// searches it: `has:attachment` asks the store. Taking it out would
    /// change the schema and with it rebuild every index.
    pub has_att: Field,
    /// Decoded subject.
    pub subject: Field,
    /// `From` addresses, one per line.
    pub from: Field,
    /// `To` addresses, one per line.
    pub to: Field,
    /// `Cc` addresses, one per line.
    pub cc: Field,
    /// `Bcc` addresses, one per line; not in `all`, so that only `bcc:`
    /// finds them.
    pub bcc: Field,
    /// Size of the raw message in bytes.
    pub size: Field,
    /// Plain-text body.
    pub body: Field,
    /// Attachment file names, one per line.
    pub att_names: Field,
    /// Extracted attachment text.
    pub att_text: Field,
    /// Catch-all (not stored) used for typo-tolerant and prefix matching.
    pub all: Field,
}

/// Build the schema and return it with its field handles.
///
/// Returns the Tantivy [`Schema`] and the [`Fields`] handles into it.
pub fn build_schema() -> (Schema, Fields) {
    let mut b = Schema::builder();
    let with_positions = |stored: bool| -> TextOptions {
        let opts = TextOptions::default().set_indexing_options(
            TextFieldIndexing::default()
                .set_tokenizer(ANALYZER)
                .set_index_option(IndexRecordOption::WithFreqsAndPositions),
        );
        if stored {
            opts.set_stored()
        } else {
            opts
        }
    };
    let with_freqs_stored = TextOptions::default()
        .set_indexing_options(
            TextFieldIndexing::default().set_tokenizer(ANALYZER).set_index_option(IndexRecordOption::WithFreqs),
        )
        .set_stored();
    let all_opts = TextOptions::default().set_indexing_options(
        TextFieldIndexing::default().set_tokenizer(ANALYZER).set_index_option(IndexRecordOption::WithFreqs),
    );
    let with_freqs = all_opts.clone();
    let fields = Fields {
        doc_id: b.add_u64_field(DOC_ID_FIELD, INDEXED | FAST | STORED),
        account: b.add_text_field("account", STRING | STORED),
        date: b.add_i64_field(DATE_FIELD, INDEXED | FAST | STORED),
        has_att: b.add_u64_field("has_att", INDEXED | FAST),
        subject: b.add_text_field("subject", with_positions(true)),
        from: b.add_text_field("from", with_freqs_stored.clone()),
        to: b.add_text_field("to", with_freqs_stored.clone()),
        cc: b.add_text_field("cc", with_freqs_stored.clone()),
        bcc: b.add_text_field("bcc", with_freqs),
        size: b.add_u64_field("size", FAST),
        body: b.add_text_field("body", with_positions(true)),
        att_names: b.add_text_field("att_names", with_freqs_stored),
        att_text: b.add_text_field("att_text", with_positions(true)),
        all: b.add_text_field("all", all_opts),
    };
    (b.build(), fields)
}

/// Build the analyzer: cut into words, and scripts written without spaces
/// into characters and pairs (see `crate::words`); drop tokens over 40
/// bytes, lower-case, fold Latin diacritics and ё.
///
/// Returns a fresh [`TextAnalyzer`].
pub fn analyzer() -> TextAnalyzer {
    TextAnalyzer::builder(WordTokenizer::default())
        .filter(RemoveLongFilter::limit(40))
        .filter(LowerCaser)
        .filter(AsciiFoldingFilter)
        .build()
}

/// Register the analyzer on `index` under [`ANALYZER`].
pub fn register_analyzer(index: &Index) {
    index.tokenizers().register(ANALYZER, analyzer());
}

/// The index term for one word, or for one or two characters of a script
/// written without spaces.
///
/// Input: text without a gap, as [`crate::words`] cuts it. Returns the folded
/// term (the longest, where the index has several), or `None` when the index
/// drops the word.
pub(crate) fn folded(word: &str) -> Option<String> {
    tokens(word).into_iter().max_by_key(String::len)
}

/// Tokenize `text` with the index analyzer.
///
/// Returns the lower-cased, folded terms in order.
pub fn tokens(text: &str) -> Vec<String> {
    let mut a = analyzer();
    let mut stream = a.token_stream(text);
    let mut out = Vec::new();
    while stream.advance() {
        out.push(stream.token().text.clone());
    }
    out
}

/// Join address display forms with newlines (names may contain commas).
///
/// Returns one `Name <email>` line per address.
fn join_addresses(addrs: &[Address]) -> String {
    addrs.iter().map(Address::display).collect::<Vec<_>>().join("\n")
}

/// Cut `s` to at most `max` characters, on a character boundary.
fn truncate_chars(s: &mut String, max: usize) {
    if let Some((byte, _)) = s.char_indices().nth(max) {
        s.truncate(byte);
    }
}

/// Join attachment texts with blank lines, keeping at most `max` characters
/// in total. Attachments past the budget contribute nothing.
///
/// Returns the joined, capped text.
fn capped_attachment_text(attachments: &[IndexAttachment], max: usize) -> String {
    let mut out = String::new();
    let mut left = max;
    for text in attachments.iter().filter_map(|a| a.text.as_deref()) {
        if left == 0 {
            break;
        }
        if !out.is_empty() {
            out.push_str("\n\n");
        }
        let mut part = text.to_string();
        truncate_chars(&mut part, left);
        left -= part.chars().count();
        out.push_str(&part);
    }
    out
}

/// Convert an [`IndexDoc`] into a Tantivy document.
///
/// The body is capped at [`MAX_BODY_CHARS`] and attachment text at
/// [`MAX_ATTACHMENT_TEXT_CHARS`]. Returns the document ready for the writer.
pub fn to_tantivy(f: &Fields, doc: &IndexDoc) -> TantivyDocument {
    let mut d = TantivyDocument::default();
    let from = join_addresses(&doc.from);
    let to = join_addresses(&doc.to);
    let cc = join_addresses(&doc.cc);
    let att_names: Vec<&str> = doc.attachments.iter().filter_map(|a| a.filename.as_deref()).collect();
    let att_names = att_names.join("\n");
    let att_text = capped_attachment_text(&doc.attachments, MAX_ATTACHMENT_TEXT_CHARS);
    let mut body = doc.body.clone();
    truncate_chars(&mut body, MAX_BODY_CHARS);

    d.add_u64(f.doc_id, doc.doc_id);
    d.add_text(f.account, &doc.account);
    d.add_i64(f.date, doc.date.unwrap_or(0));
    d.add_u64(f.has_att, u64::from(!doc.attachments.is_empty()));
    d.add_text(f.subject, &doc.subject);
    d.add_text(f.from, &from);
    d.add_text(f.to, &to);
    d.add_text(f.cc, &cc);
    d.add_text(f.bcc, join_addresses(&doc.bcc));
    d.add_u64(f.size, doc.size);
    d.add_text(f.body, &body);
    d.add_text(f.att_names, &att_names);
    d.add_text(f.att_text, &att_text);
    for text in [&doc.subject, &from, &to, &cc, &body, &att_names, &att_text] {
        d.add_text(f.all, text);
    }
    d
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The analyzer's name is stored with every text field of an index: it
    /// changes, and every index is rebuilt, exactly when it is raised here.
    #[test]
    fn every_text_field_stores_the_analyzer_s_version() {
        assert_eq!(ANALYZER, "words-2");
        let (schema, _) = build_schema();
        let names: Vec<String> = schema
            .fields()
            .filter_map(|(_, entry)| match entry.field_type() {
                tantivy::schema::FieldType::Str(options) => {
                    options.get_indexing_options().map(|indexing| indexing.tokenizer().to_string())
                }
                // `FieldType` is Tantivy's; only text fields have an analyzer.
                _ => None,
            })
            .filter(|name| name != "raw")
            .collect();
        assert!(!names.is_empty());
        assert!(names.iter().all(|name| name == ANALYZER), "{names:?}");
    }

    /// The analyzer lower-cases, folds diacritics and splits on punctuation.
    #[test]
    fn tokens_lowercase_fold_and_split() {
        assert_eq!(tokens("Héllo, WORLD-wide Договор"), vec!["hello", "world", "wide", "договор"]);
    }

    /// Attachment text is capped across all attachments, char-safely.
    #[test]
    fn attachment_text_is_capped_in_total() {
        let att = |t: &str| IndexAttachment { text: Some(t.into()), ..IndexAttachment::default() };
        let atts = [att("ёжик"), att("туман"), att("never")];
        assert_eq!(capped_attachment_text(&atts, 6), "ёжик\n\nту");
        assert_eq!(capped_attachment_text(&atts, 100), "ёжик\n\nтуман\n\nnever");
    }
}
