//! The parsed form of one message, as produced by `rimu-mime`.

use serde::{Deserialize, Serialize};

use crate::{Address, DocId, IndexAttachment, IndexDoc};

/// One attachment or inline part of a parsed message.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct ParsedAttachment {
    /// File name, if the part has one.
    pub filename: Option<String>,
    /// Lower-cased MIME type, e.g. `application/pdf`.
    pub mime: String,
    /// Decoded size in bytes.
    pub size: u64,
    /// `Content-ID` without angle brackets, for `cid:` references.
    pub content_id: Option<String>,
    /// True when the part is marked `Content-Disposition: inline`.
    pub inline: bool,
    /// Extracted plain text, if the type is supported.
    pub text: Option<String>,
}

/// Everything the store and the search indexes need from one raw message.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct ParsedMessage {
    /// Normalized `Message-ID` without angle brackets; synthesized from the
    /// headers when the message has none.
    pub message_id: String,
    /// Normalized ids from `In-Reply-To`.
    pub in_reply_to: Vec<String>,
    /// Normalized ids from `References`, oldest first.
    pub references: Vec<String>,
    /// `Date` header as Unix seconds (UTC), if parseable.
    pub date: Option<i64>,
    /// Decoded subject, trimmed.
    pub subject: String,
    /// `From` addresses.
    pub from: Vec<Address>,
    /// `To` addresses.
    pub to: Vec<Address>,
    /// `Cc` addresses.
    pub cc: Vec<Address>,
    /// `Bcc` addresses (present on sent mail and drafts).
    pub bcc: Vec<Address>,
    /// `Reply-To` addresses.
    pub reply_to: Vec<Address>,
    /// Plain-text body (HTML parts converted to text), capped in length.
    pub body_text: String,
    /// The first line or two of the body, whitespace collapsed, for lists.
    pub preview: String,
    /// True when the message has an HTML body part.
    pub has_html: bool,
    /// Attachments in MIME order. Nameless inline images are omitted.
    pub attachments: Vec<ParsedAttachment>,
}

impl ParsedMessage {
    /// Build the search document for this message.
    ///
    /// Inputs: the store id assigned to the message and the owning account's
    /// name as matched by `account:`. Returns an [`IndexDoc`] holding copies
    /// of the searchable fields; its size is 0, for the caller, who has the
    /// raw message, to set.
    pub fn to_index_doc(&self, doc_id: DocId, account: &str) -> IndexDoc {
        IndexDoc {
            doc_id,
            account: account.to_string(),
            date: self.date,
            subject: self.subject.clone(),
            from: self.from.clone(),
            to: self.to.clone(),
            cc: self.cc.clone(),
            bcc: self.bcc.clone(),
            size: 0,
            body: self.body_text.clone(),
            attachments: self
                .attachments
                .iter()
                .map(|a| IndexAttachment {
                    filename: a.filename.clone(),
                    mime: a.mime.clone(),
                    size: a.size,
                    text: a.text.clone(),
                })
                .collect(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn index_doc_copies_searchable_fields() {
        let parsed = ParsedMessage {
            subject: "Hi".into(),
            body_text: "body".into(),
            date: Some(5),
            attachments: vec![ParsedAttachment {
                filename: Some("a.pdf".into()),
                mime: "application/pdf".into(),
                size: 3,
                text: Some("pdf text".into()),
                ..Default::default()
            }],
            ..Default::default()
        };
        let doc = parsed.to_index_doc(7, "me@example.com");
        assert_eq!((doc.doc_id, doc.account.as_str(), doc.date), (7, "me@example.com", Some(5)));
        assert_eq!((doc.subject.as_str(), doc.body.as_str()), ("Hi", "body"));
        assert_eq!(doc.attachments[0].text.as_deref(), Some("pdf text"));
    }
}
