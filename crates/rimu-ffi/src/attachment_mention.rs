//! The missing-attachment check across the bridge: a pure call the compose
//! window makes after each pause in typing (see `rimu_core::attachment_mention`).

use crate::Rimu;

#[uniffi::export]
impl Rimu {
    /// Find a word or phrase in a draft that says a file is attached.
    ///
    /// Inputs: the subject, the body in Markdown as the editor holds it, and
    /// the sending account's signature as the editor wrote it into the body
    /// (without its `-- ` line; `None` or empty when there is none). Quoted
    /// mail, attribution lines, the signature, a forwarded message's header,
    /// link targets, image references and addresses are not read, nor the
    /// subject of a reply or forward. Nothing is read from the store.
    /// Returns the word or phrase exactly as the user wrote it ("Attached",
    /// "во вложении"), or `None` when the draft has none.
    pub fn attachment_mention(&self, subject: String, markdown: String, signature: Option<String>) -> Option<String> {
        rimu_core::attachment_mention(&subject, &markdown, signature.as_deref())
    }

    /// The text the user wrote in a draft, for saving it as a template.
    ///
    /// Inputs: the body in Markdown as the editor holds it and the sending
    /// account's signature as the editor wrote it into the body (`None` or
    /// empty when there is none). Quoted mail, the line that introduces it,
    /// the signature and a forwarded message are left out by the rules of
    /// [`Rimu::attachment_mention`]; the rest keeps its Markdown. Nothing is
    /// read from the store. Returns the user's lines without empty lines at
    /// either end; empty when there are none.
    pub fn own_markdown(&self, markdown: String, signature: Option<String>) -> String {
        rimu_core::own_markdown(&markdown, signature.as_deref())
    }
}

#[cfg(test)]
mod tests {
    use crate::Rimu;

    /// The check crosses the bridge: the body's own text, then a new mail's
    /// subject; quotes, the signature and a reply's subject are left out.
    #[test]
    fn the_attachment_check_crosses_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let check = |subject: &str, markdown: &str, signature: Option<&str>| {
            rimu.attachment_mention(subject.into(), markdown.into(), signature.map(str::to_string))
        };
        assert_eq!(check("", "Please see Attached.", None).as_deref(), Some("Attached"));
        assert_eq!(check("", "Файл во вложении", None).as_deref(), Some("во вложении"));
        assert_eq!(check("", "Ok\n\nAnna <a@x.io> wrote:\n\n> attached", None), None);
        assert_eq!(check("", "Ok\n\n-- \nAttachments are confidential", Some("Attachments are confidential")), None);
        assert_eq!(check("Re: pièce jointe", "Ok", None), None);
        assert_eq!(check("Pièce jointe", "Ok", None).as_deref(), Some("Pièce jointe"));
        assert_eq!(check("", "", None), None);
        assert_eq!(
            rimu.own_markdown("Hi\n\n-- \nGleb\n\n> quoted".into(), Some("Gleb".into())),
            "Hi"
        );
    }
}
