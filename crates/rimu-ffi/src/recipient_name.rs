//! A recipient's name across the bridge: a pure call the compose window
//! makes to fill template fields such as `{first name}` (see
//! `rimu_core::recipient_name`).

use crate::Rimu;

/// A recipient's name as a template writes it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RecipientNameInfo {
    /// The given name ("Anna"); `None` when none was found.
    pub first: Option<String>,
    /// The whole name, given name first ("Anna Petrova"); the given name
    /// alone when the display name is not a personal name; `None` when
    /// nothing was found.
    pub full: Option<String>,
}

impl From<rimu_core::RecipientName> for RecipientNameInfo {
    /// Convert the core's answer.
    ///
    /// Input: the name the core found. Returns the same fields for the app.
    fn from(name: rimu_core::RecipientName) -> Self {
        Self { first: name.first, full: name.full }
    }
}

#[uniffi::export]
impl Rimu {
    /// Work out how to address a recipient by name.
    ///
    /// Inputs: the name on their address as mail carries it (`None`, empty,
    /// quoted or the address again are all fine), their e-mail address, and,
    /// in a reply, the text of their message as Markdown or plain text
    /// (`None` otherwise). The display name is used when it is a personal
    /// name, then the name they signed their message with when it agrees
    /// with their display name or address, then an address like
    /// `anna.petrova@…`; companies and role mailboxes give nothing. Nothing
    /// is read from the store. Returns the first name and the full name,
    /// capitalised, each `None` when not found.
    pub fn recipient_name(
        &self,
        display_name: Option<String>,
        address: String,
        answered_markdown: Option<String>,
    ) -> RecipientNameInfo {
        rimu_core::recipient_name(display_name.as_deref(), &address, answered_markdown.as_deref()).into()
    }
}

#[cfg(test)]
mod tests {
    use super::RecipientNameInfo;
    use crate::Rimu;

    /// The name crosses the bridge from each of its three sources, and a
    /// role mailbox gives nothing.
    #[test]
    fn the_recipient_name_crosses_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let name = |display_name: Option<&str>, address: &str, answered: Option<&str>| {
            rimu.recipient_name(display_name.map(str::to_string), address.into(), answered.map(str::to_string))
        };
        let found = |first: &str, full: &str| RecipientNameInfo { first: Some(first.into()), full: Some(full.into()) };
        assert_eq!(name(Some("Petrova, Anna"), "ap@example.com", None), found("Anna", "Anna Petrova"));
        assert_eq!(
            name(None, "anna77@example.com", Some("Sure.\n\nThanks, Anna\n\n> Can you?")),
            found("Anna", "Anna")
        );
        assert_eq!(name(None, "anna.petrova+news@example.com", None), found("Anna", "Anna"));
        assert_eq!(
            name(Some("ACME Billing"), "billing@acme.com", Some("Paid.\n\nBilling")),
            RecipientNameInfo { first: None, full: None }
        );
    }
}
