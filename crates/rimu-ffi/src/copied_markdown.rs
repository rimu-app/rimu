//! Copying mail as Markdown across the bridge: one message or a whole
//! conversation as the text for the clipboard (see
//! `rimu_core::Core::copied_markdown`).

use std::cell::RefCell;

use rimu_core::{CopiedMessage, CopyScope, OpenQuotes, ShownMessage};
use rimu_translate::Markup;

use crate::error::RimuError;
use crate::types::MessageLayout;
use crate::{Result, Rimu};

/// A message of the conversation text is copied from.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MarkdownMessage {
    /// The message.
    pub message_id: u64,
    /// Its date as the text names it ("27 November 2026, 18:20"); empty
    /// when it has none.
    pub date: String,
    /// The translation it is shown in; `None` for the original.
    pub translation: Option<MarkdownTranslation>,
    /// Its layout.
    pub layout: MessageLayout,
    /// Whether the reader asked for its remote content.
    pub allow_remote: bool,
    /// The words of the search that are marked in it.
    pub terms: Vec<String>,
    /// The quoted earlier messages that are open; the others are left out.
    pub quotes: MarkdownQuotes,
}

/// The quoted earlier messages of a mail that are open on screen.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum MarkdownQuotes {
    /// Those down to a level: 0 for none, 1 for the message being answered.
    Levels {
        /// The level.
        count: u32,
    },
    /// Those at these places among the `<details class="rimu-quote">`
    /// elements of the rendered document, from 0.
    Open {
        /// The places.
        places: Vec<u32>,
    },
}

impl From<MarkdownQuotes> for OpenQuotes {
    /// Convert to the core's type.
    fn from(quotes: MarkdownQuotes) -> Self {
        match quotes {
            MarkdownQuotes::Levels { count } => OpenQuotes::Levels(count as usize),
            MarkdownQuotes::Open { places } => OpenQuotes::These(places.into_iter().map(|at| at as usize).collect()),
        }
    }
}

/// The translation a message is shown in.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MarkdownTranslation {
    /// The message's language, as `message_language` gives it.
    pub from: String,
    /// The language it is translated into.
    pub to: String,
    /// The name of the message's language, for the line that says so ("Russian").
    pub language_name: String,
}

/// What is copied of a conversation.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum MarkdownScope {
    /// One of its messages.
    Message {
        /// The message.
        message_id: u64,
    },
    /// All of them.
    Conversation {
        /// The subject above the conversation, as shown.
        subject: String,
    },
}

/// Mail as Markdown, for the clipboard.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CopiedMarkdown {
    /// The text.
    pub markdown: String,
    /// How many messages were asked for.
    pub messages: u32,
    /// How many of them are encrypted and did not open; the text says so in
    /// place of theirs.
    pub encrypted: u32,
}

#[uniffi::export]
impl Rimu {
    /// One message or a whole conversation as Markdown for the clipboard.
    ///
    /// Inputs: the messages of the conversation, oldest first (for one
    /// message that one is enough), and what is copied. Quoted earlier
    /// messages that are closed are left out; a conversation keeps one that
    /// is nowhere else in it. Reads the store and, for a message shown
    /// translated, translates it (its texts are remembered from showing it).
    /// Returns the text and what is in it, `NotFound` when a message is
    /// gone, and what `render_message_translated` returns when a
    /// translation cannot be made.
    pub fn copied_markdown(&self, messages: Vec<MarkdownMessage>, scope: MarkdownScope) -> Result<CopiedMarkdown> {
        let failure: RefCell<Option<RimuError>> = RefCell::new(None);
        let translate = |index: usize, fragments: &[&str]| -> Vec<String> {
            let shown = messages.get(index).and_then(|message| message.translation.as_ref());
            let Some(shown) = shown.filter(|_| failure.borrow().is_none()) else {
                return Vec::new();
            };
            match self.translation.translate(&shown.from, &shown.to, fragments, Markup::Html) {
                Ok(translated) => translated,
                Err(error) => {
                    *failure.borrow_mut() = Some(error);
                    Vec::new()
                }
            }
        };
        let wanted: Vec<CopiedMessage> = messages
            .iter()
            .map(|message| CopiedMessage {
                doc_id: message.message_id,
                date: message.date.clone(),
                translated_from: message.translation.as_ref().map(|shown| shown.language_name.clone()),
                shown: ShownMessage {
                    layout: message.layout.into(),
                    load_once: message.allow_remote,
                    terms: message.terms.clone(),
                    open: message.quotes.clone().into(),
                },
            })
            .collect();
        let scope = match scope {
            MarkdownScope::Message { message_id } => CopyScope::Message(message_id),
            MarkdownScope::Conversation { subject } => CopyScope::Conversation { subject },
        };
        let copied = self.core.copied_markdown(&wanted, &scope, &translate)?;
        if let Some(error) = failure.into_inner() {
            return Err(error);
        }
        Ok(CopiedMarkdown {
            markdown: copied.markdown,
            messages: copied.messages as u32,
            encrypted: copied.encrypted as u32,
        })
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use rimu_store::{Flags, Location, MailboxRole};
    use rimu_translate::{TextTranslator, TranslateError};

    use super::*;

    /// Translates two words, or fails every time.
    struct Words {
        /// Whether every call fails.
        fails: bool,
    }

    impl TextTranslator for Words {
        fn translate(
            &self,
            from: &str,
            to: &str,
            texts: &[&str],
            _markup: Markup,
        ) -> std::result::Result<Vec<String>, TranslateError> {
            assert_eq!((from, to), ("ru", "en"));
            if self.fails {
                return Err(TranslateError::NotInstalled("ru-en".to_string()));
            }
            Ok(texts.iter().map(|text| text.replace("Привет", "Hello").replace("Фото", "Photos")).collect())
        }
    }

    /// Opens a core in a new directory with one Russian message.
    ///
    /// Returns the directory guard, the core and the message to copy, which
    /// is shown in English.
    fn with_mail() -> (tempfile::TempDir, Arc<Rimu>, MarkdownMessage) {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let mailbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let raw = "Message-ID: <1@x>\r\nFrom: Anna <anna@example.com>\r\nSubject: Фото\r\n\
                   Content-Type: text/html; charset=utf-8\r\n\r\n<p>Привет, <b>Anna</b></p>\r\n";
        let location = Location { mailbox, uid: 1, flags: Flags::default(), modseq: None };
        let message_id = rimu.core.ingest(&location, raw.as_bytes()).unwrap().doc_id;
        let translation =
            Some(MarkdownTranslation { from: "ru".into(), to: "en".into(), language_name: "Russian".into() });
        let message = MarkdownMessage {
            message_id,
            date: "5 March 2026, 09:07".into(),
            translation,
            layout: MessageLayout::AsSent,
            allow_remote: false,
            terms: Vec::new(),
            quotes: MarkdownQuotes::Levels { count: 0 },
        };
        (dir, rimu, message)
    }

    #[test]
    fn a_message_crosses_as_it_is_shown() {
        let (_dir, rimu, shown) = with_mail();
        rimu.set_translator(Arc::new(Words { fails: false }));
        let scope = MarkdownScope::Message { message_id: shown.message_id };
        let translated = rimu.copied_markdown(vec![shown.clone()], scope.clone()).unwrap();
        assert_eq!(
            translated.markdown,
            "# Photos\n\n- From: Anna <anna@example.com>\n- Date: 5 March 2026, 09:07\n- Translated from Russian\n\n\
             Hello, **Anna**\n"
        );
        assert_eq!((translated.messages, translated.encrypted), (1, 0));

        let original = MarkdownMessage { translation: None, ..shown };
        let copied = rimu.copied_markdown(vec![original], scope).unwrap();
        assert!(copied.markdown.ends_with("09:07\n\nПривет, **Anna**\n"), "{}", copied.markdown);
    }

    #[test]
    fn a_conversation_crosses_with_its_subject() {
        let (_dir, rimu, shown) = with_mail();
        let original = MarkdownMessage { translation: None, ..shown };
        let scope = MarkdownScope::Conversation { subject: "Photos".into() };
        let copied = rimu.copied_markdown(vec![original], scope).unwrap();
        assert!(copied.markdown.starts_with("# Photos\n\n## Anna, 5 March 2026, 09:07\n\n- From: anna@example.com\n"));
    }

    /// Half a translation is not copied as if it were whole.
    #[test]
    fn a_translation_that_fails_is_an_error() {
        let (_dir, rimu, shown) = with_mail();
        rimu.set_translator(Arc::new(Words { fails: true }));
        let scope = MarkdownScope::Message { message_id: shown.message_id };
        assert!(rimu.copied_markdown(vec![shown], scope).is_err());
    }

    #[test]
    fn a_message_that_is_gone_is_an_error() {
        let (_dir, rimu, shown) = with_mail();
        let gone = MarkdownMessage { message_id: shown.message_id + 9, translation: None, ..shown };
        let scope = MarkdownScope::Message { message_id: gone.message_id };
        assert!(rimu.copied_markdown(vec![gone], scope).is_err());
    }
}
