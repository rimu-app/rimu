//! Unsubscribing from mailing lists: the `List-Unsubscribe` links of a
//! stored message (RFC 2369), the one-click request (RFC 8058) and the
//! unsubscribe message.
//!
//! Nothing is stored per message: the links are read from the raw file each
//! time they are asked for, and the action functions read them again rather
//! than taking a link from the caller. A message is offered only when it
//! has one `From` field with one address, it has no copy in Junk, Sent or
//! Drafts, and it does not come from one of the user's own addresses.
//! Whether its sender passes the provider check that guards remote images
//! (see `sender_trust.rs`) does not decide the offer: the offer says so
//! ([`UnsubscribeOffer::sender_verified`]) and the app warns before it acts
//! for a sender the provider did not confirm. The core sends nothing
//! itself: the one-click request goes through the [`OneClickPost`] the
//! caller passes, the message through the outbox.

use std::time::Duration;

use rimu_mime::{list_unsubscribe, no_extract, parse_message, ListUnsubscribe};
use rimu_model::{Address, DocId};
use rimu_net::{plain_https_url, OneClickPost};
use rimu_store::OutboxId;

use crate::actions::unix_now;
use crate::compose::Draft;
use crate::error::{CoreError, Result};
use crate::file_messages::is_file_id;
use crate::read::{copy_kind, CopyKind};
use crate::reply::addressed_to;
use crate::sender_trust::{from_field_count, sender_verified};
use crate::Core;

/// The subject of an unsubscribe message whose link gives none.
pub const DEFAULT_UNSUBSCRIBE_SUBJECT: &str = "unsubscribe";

/// How a message lets the user unsubscribe.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UnsubscribeMethod {
    /// A one-click POST to an `https:` link (RFC 8058).
    OneClick {
        /// The link, normalized.
        url: String,
        /// Its host, lower-case.
        host: String,
    },
    /// A message to the address of a `mailto:` link.
    Email {
        /// The recipient.
        address: String,
        /// The link's subject, cleaned; may be empty.
        subject: String,
        /// The link's body, cleaned; may be empty.
        body: String,
    },
    /// A web page to open in the browser.
    WebPage {
        /// The link, normalized.
        url: String,
        /// Its host, lower-case.
        host: String,
    },
}

/// What unsubscribing from a message's sender would do.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UnsubscribeOffer {
    /// The message's `From` address, lower-cased.
    pub sender: String,
    /// The user's address the message was sent to, when it is one of the
    /// holding account's own addresses; otherwise that account's default
    /// `From` address. An unsubscribe message is sent from it.
    pub own_address: String,
    /// The method to use.
    pub method: UnsubscribeMethod,
    /// Whether the account's provider vouches for the sender by its
    /// `Authentication-Results` (the check that guards remote images,
    /// applied whatever the body type). When it does not, the message may
    /// not be from `sender` at all, and the app says so before it acts.
    pub sender_verified: bool,
}

/// Pick the unsubscribe method a message's links allow.
///
/// Input: the links read from the message. Only `https:` links that are
/// plain (a host name, no credentials, the default port; see
/// [`plain_https_url`]) count, the first one of them is used. In order of
/// preference: one-click when `List-Unsubscribe-Post` asks for it and there
/// is such a link, then the first `mailto:` link, then the `https:` link as
/// a web page. Returns the method, or `None` when there is none.
pub(crate) fn choose_method(found: &ListUnsubscribe) -> Option<UnsubscribeMethod> {
    let page = found.https.iter().find_map(|uri| plain_https_url(uri).ok());
    match (page, found.mailto.first()) {
        (Some(page), _) if found.one_click_post => Some(UnsubscribeMethod::OneClick { url: page.url, host: page.host }),
        (_, Some(mail)) => Some(UnsubscribeMethod::Email {
            address: mail.address.clone(),
            subject: mail.subject.clone(),
            body: mail.body.clone(),
        }),
        (Some(page), None) => Some(UnsubscribeMethod::WebPage { url: page.url, host: page.host }),
        (None, None) => None,
    }
}

impl Core {
    /// What unsubscribing from a message's sender would do.
    ///
    /// Input: the message. Reads its `List-Unsubscribe` and
    /// `List-Unsubscribe-Post` fields from the stored file and picks a
    /// method (see [`choose_method`]). The offer is made only when the
    /// message has exactly one `From` field with exactly one address; no
    /// copy in Junk, Sent or Drafts; and a sender that is none of the
    /// user's addresses in any account. A sender the account's provider
    /// does not vouch for is offered too, with `sender_verified` false. A
    /// message opened from a file is never offered. Returns the offer,
    /// `None` when any of that fails, or a store error.
    pub fn unsubscribe_offer(&self, doc_id: DocId) -> Result<Option<UnsubscribeOffer>> {
        if is_file_id(doc_id) {
            return Ok(None);
        }
        let raw = self.store().raw_message(doc_id)?;
        let Some(method) = choose_method(&list_unsubscribe(&raw)) else {
            return Ok(None);
        };
        // With two `From` fields readers disagree about who the sender is,
        // so there is no one sender to leave.
        if from_field_count(&raw) != 1 {
            return Ok(None);
        }
        let Some(parsed) = parse_message(&raw, &no_extract) else {
            return Ok(None);
        };
        let [from] = parsed.from.as_slice() else {
            return Ok(None);
        };
        let Some(sender) = from.email.as_deref().map(|email| email.trim().to_lowercase()).filter(|e| !e.is_empty())
        else {
            return Ok(None);
        };
        for (_, role) in self.store().mailboxes_of(doc_id)? {
            match copy_kind(role) {
                CopyKind::Junk | CopyKind::Own => return Ok(None),
                CopyKind::Received => {}
            }
        }
        let account_id = self.store().message_account(doc_id)?;
        let account = self.store().account(account_id)?;
        let host = account.imap.as_ref().map(|(host, _)| host.as_str());
        // Whether it is the user's own mail is asked about the address
        // as written: the user's `Rémi@` is not the mailbox `rémi@`.
        let written = from.email.as_deref().unwrap_or_default();
        if self.is_own_address(written)? {
            return Ok(None);
        }
        let sender_verified = sender_verified(&raw, host, &sender);
        let mine = self.own_addresses(account_id)?;
        let own_address = match addressed_to(&mine, parsed.to.iter().chain(&parsed.cc)) {
            Some(address) => address,
            None => self.store().sender_for(account_id, None)?.email,
        };
        Ok(Some(UnsubscribeOffer { sender, own_address, method, sender_verified }))
    }

    /// Unsubscribe with a one-click request.
    ///
    /// Inputs: the message and the client to send with. The offer is worked
    /// out again from the stored message (the link never comes from the
    /// caller); unless it is [`UnsubscribeMethod::OneClick`] this is
    /// [`CoreError::NoUnsubscribe`] and nothing is sent. A sender the
    /// provider did not confirm is asked like any other (the app warned
    /// before the button). The client POSTs
    /// `List-Unsubscribe=One-Click` to the link; only when that succeeds is
    /// the sender recorded as unsubscribed. Returns `Ok(())`, or
    /// [`CoreError::Unsubscribe`] with nothing recorded when the request
    /// was refused or failed.
    pub fn unsubscribe_one_click(&self, doc_id: DocId, poster: &impl OneClickPost) -> Result<()> {
        let offer = self.unsubscribe_offer(doc_id)?.ok_or(CoreError::NoUnsubscribe)?;
        let url = match &offer.method {
            UnsubscribeMethod::OneClick { url, .. } => url,
            UnsubscribeMethod::Email { .. } | UnsubscribeMethod::WebPage { .. } => {
                return Err(CoreError::NoUnsubscribe)
            }
        };
        poster.post_one_click(url).map_err(CoreError::Unsubscribe)?;
        self.store().add_unsubscribe_request(&offer.sender, unix_now())?;
        Ok(())
    }

    /// Unsubscribe by sending the message a `mailto:` link asks for.
    ///
    /// Inputs: the message and the undo-send delay. The offer is worked out
    /// again from the stored message; unless it is
    /// [`UnsubscribeMethod::Email`] this is [`CoreError::NoUnsubscribe`]; a
    /// sender the provider did not confirm is written to like any other.
    /// The message is queued in the outbox ([`Core::send`]) from the
    /// account holding the original, from the offer's `own_address`, to
    /// the link's address only (no Cc, no Bcc, no signature, no
    /// attachments), with the link's subject ([`DEFAULT_UNSUBSCRIBE_SUBJECT`]
    /// when it gives none) and the link's body. The body goes in as the
    /// draft's Markdown unchanged, so the plain-text part, which list
    /// software reads, is exactly the link's body; in the HTML part raw HTML
    /// is shown as text and unsafe link schemes are blanked by the Markdown
    /// writer, and the message has no attachments for a `cid:` image to
    /// show, so the most a link's body can add is formatting, or a link or
    /// remote image in a message that goes only to the list's own address
    /// (the copy in Sent loads no remote content unless the user always
    /// allows it from their own address). Then the sender is recorded as
    /// unsubscribed; when the app undoes the send it clears that with
    /// [`Core::set_unsubscribe_requested`]. Returns the outbox id.
    pub fn unsubscribe_email(&self, doc_id: DocId, undo_window: Duration) -> Result<OutboxId> {
        let offer = self.unsubscribe_offer(doc_id)?.ok_or(CoreError::NoUnsubscribe)?;
        let (address, subject, body) = match offer.method {
            UnsubscribeMethod::Email { address, subject, body } => (address, subject, body),
            UnsubscribeMethod::OneClick { .. } | UnsubscribeMethod::WebPage { .. } => {
                return Err(CoreError::NoUnsubscribe)
            }
        };
        let subject = if subject.trim().is_empty() { DEFAULT_UNSUBSCRIBE_SUBJECT.to_string() } else { subject };
        let draft = Draft {
            account: self.store().message_account(doc_id)?,
            from: Some(offer.own_address),
            to: vec![Address { name: None, email: Some(address) }],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject,
            markdown: body,
            in_reply_to: None,
            forward_of: None,
            quoted: None,
            attachments: Vec::new(),
            adds_signature: None,
        };
        let id = self.send(&draft, undo_window)?;
        self.store().add_unsubscribe_request(&offer.sender, unix_now())?;
        Ok(id)
    }

    /// Record or forget that the user unsubscribed from a sender.
    ///
    /// Inputs: the sender's address (case and surrounding spaces do not
    /// matter) and whether it is unsubscribed. Recording keeps an earlier
    /// time; forgetting is how the app undoes an unsubscribe message it
    /// took back. Returns a store error on failure.
    pub fn set_unsubscribe_requested(&self, email: &str, requested: bool) -> Result<()> {
        if requested {
            self.store().add_unsubscribe_request(email, unix_now())?;
        } else {
            self.store().remove_unsubscribe_request(email)?;
        }
        Ok(())
    }

    /// Every sender the user unsubscribed from, lower-cased, ordered by
    /// address. Returns the list, or a store error.
    pub fn unsubscribe_requested_senders(&self) -> Result<Vec<String>> {
        Ok(self.store().unsubscribe_requests()?)
    }

    /// Whether an address is one of the user's own, in any account.
    ///
    /// Input: the address, in any spelling. Returns true when it is the
    /// mailbox of an account's address or of one of its aliases.
    pub(crate) fn is_own_address(&self, email: &str) -> Result<bool> {
        Ok(self.all_own_addresses()?.contains(&rimu_model::mailbox_key(email)))
    }
}

#[cfg(test)]
mod tests {
    use rimu_mime::parse_list_unsubscribe;

    use super::*;

    /// The method one `List-Unsubscribe` value gives.
    fn method(links: &str, one_click: bool) -> Option<UnsubscribeMethod> {
        let post: Vec<String> = one_click.then(|| "List-Unsubscribe=One-Click".to_string()).into_iter().collect();
        choose_method(&parse_list_unsubscribe(&[links.to_string()], &post))
    }

    /// A one-click or page method for a URL on news.example.com.
    fn on_news(path: &str, one_click: bool) -> UnsubscribeMethod {
        let (url, host) = (format!("https://news.example.com{path}"), "news.example.com".to_string());
        if one_click {
            UnsubscribeMethod::OneClick { url, host }
        } else {
            UnsubscribeMethod::WebPage { url, host }
        }
    }

    #[test]
    fn one_click_comes_first_then_mail_then_the_page() {
        let both = "<mailto:leave@news.example.com?subject=stop>, <https://News.Example.com/u>";
        assert_eq!(method(both, true), Some(on_news("/u", true)));
        let mail = UnsubscribeMethod::Email {
            address: "leave@news.example.com".into(),
            subject: "stop".into(),
            body: String::new(),
        };
        assert_eq!(method(both, false), Some(mail.clone()));
        assert_eq!(method("<mailto:leave@news.example.com?subject=stop>", true), Some(mail));
        assert_eq!(method("<https://news.example.com/u>", false), Some(on_news("/u", false)));
        assert_eq!(method("", true), None);
    }

    #[test]
    fn only_plain_https_links_count() {
        let unplain = "<http://news.example.com/a>, <https://10.0.0.1/b>, <https://u:p@news.example.com/c>, \
            <https://news.example.com:8443/d>, <https://news.example.com/e>";
        assert_eq!(method(unplain, true), Some(on_news("/e", true)));
        assert_eq!(method("<http://news.example.com/a>", true), None);
        assert_eq!(method("<https://[::1]/a>", false), None);
    }
}
