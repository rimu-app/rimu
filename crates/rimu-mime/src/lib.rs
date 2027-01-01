//! Parse raw RFC 5322 mail into Rimu's [`rimu_model::ParsedMessage`], and build
//! outgoing mail ([`build_message`]).
//!
//! The heavy lifting (MIME structure, charsets, encoded words) is done by
//! `mail-parser`; this crate maps its output to the model, caps text sizes and
//! normalizes ids. It does no I/O.

mod auth_results;
mod calendar;
mod charset;
mod compose;
mod display;
mod draft_original;
mod encrypted;
mod entity_writer;
mod files;
mod header_fields;
mod header_list;
mod html_tags;
mod ids;
mod legacy_display;
mod list_unsubscribe;
mod parse;
mod protect;
mod redate;
mod sign;
mod signed;
mod stray_tags;
mod text;
mod tnef;
mod unwrapped;

pub use auth_results::{authentication_results, parse_authentication_results, AuthResults, MethodResult};
pub use calendar::{calendar_attachments, invitation_calendar, CalendarAttachment, MAX_CALENDAR_BYTES};
pub use compose::{
    build_draft_message, build_message, envelope_recipients, new_message_id, OutgoingAttachment, OutgoingCalendar,
    OutgoingMessage,
};
pub use display::{
    attachment_data, display_body, inline_part, inline_part_digest, listed_attachment_data, AttachmentData,
    DisplayBody, InlinePart,
};
pub use draft_original::{without_draft_original, DraftOriginal};
pub use encrypted::{encrypted_message, is_encrypted, EncryptedMessage};
pub use header_list::{header_list, HeaderField};
pub use ids::{normalize_content_id, synthetic_message_id};
pub use list_unsubscribe::{
    list_unsubscribe, parse_list_unsubscribe, ListUnsubscribe, UnsubscribeMail, MAX_UNSUBSCRIBE_URIS,
    MAX_UNSUBSCRIBE_URI_BYTES,
};
pub use parse::{
    no_extract, parse_message, parse_message_uncapped, Extractor, MAX_ATTACHMENT_TEXT_CHARS, MAX_BODY_CHARS,
    PREVIEW_CHARS,
};
pub use protect::{
    encrypted_pgp_message, encrypted_smime_message, protected_entity, with_header_field, HIDDEN_SUBJECT,
};
pub use redate::redate;
pub use sign::{signable_entity, signed_multipart};
pub use signed::{
    autocrypt_headers, is_opaque_signed, signed_message, with_body_entity, with_decrypted_entity, SignatureKind,
    SignedMessage,
};
