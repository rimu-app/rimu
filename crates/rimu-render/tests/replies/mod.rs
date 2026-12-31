//! One conversation of three messages, written the way each mail program
//! quotes: [`ANSWER`] answers [`SECOND`], which answers [`FIRST`]. All of it
//! is made up; the markup is modelled on mail from those programs.

/// The own text of the last message.
pub const ANSWER: &str = "Monday is fine.";

/// The own text of the second message, quoted at level 1.
pub const SECOND: &str = "Shall we take the corner stand?";

/// The text of the first message, quoted at level 2.
pub const FIRST: &str = "The fair opens at nine.";

/// The body of a mail.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Body {
    /// HTML as sent.
    Html(String),
    /// Decoded plain text.
    Text(String),
}

/// The conversation in one program's shape.
#[derive(Debug, Clone)]
pub struct Chain {
    /// The mail program.
    pub program: &'static str,
    /// The first message, the second, and the last, oldest first.
    pub messages: [Body; 3],
}

/// Who a quoted message is from, in the line or block above it.
struct Quoted {
    /// The name.
    name: &'static str,
    /// The address.
    address: &'static str,
    /// The day and time.
    date: &'static str,
}

/// The writer of [`SECOND`].
const TOMAS: Quoted = Quoted { name: "Tomás Ruiz", address: "tomas@fair.example", date: "23 November 2026 10:05" };

/// The writer of [`FIRST`].
const MIRA: Quoted = Quoted { name: "Mira Chen", address: "mira@fair.example", date: "22 November 2026 09:12" };

/// Makes a chain from how a program writes a paragraph of its own and a quote.
///
/// Inputs: the program, how it wraps a whole mail, how it writes own text,
/// and how it quotes a message, given its body.
fn html_chain(
    program: &'static str,
    mail: fn(&str) -> String,
    own: fn(&str) -> String,
    quote: fn(&Quoted, &str) -> String,
) -> Chain {
    let first = own(FIRST);
    let second = own(SECOND) + &quote(&MIRA, &first);
    let last = own(ANSWER) + &quote(&TOMAS, &second);
    Chain { program, messages: [first, second, last].map(|body| Body::Html(mail(&body))) }
}

/// Outlook's header block, with the label it has for the date.
fn header_block(quoted: &Quoted, date_label: &str) -> String {
    format!(
        "<b>From:</b> {} &lt;{}&gt;<br><b>{date_label}:</b> {}<br><b>To:</b> Anna Berg &lt;anna@fair.example&gt;<br>\
         <b>Subject:</b> Re: Stand",
        quoted.name, quoted.address, quoted.date
    )
}

/// Word's wrapper around the mail of Outlook for Windows and Mac.
fn word_mail(body: &str) -> String {
    format!(
        "<html xmlns:o=\"urn:schemas-microsoft-com:office:office\"><head><style><!--p.MsoNormal {{margin:0in}}--></style>\
         </head><body lang=\"EN-US\"><div class=\"WordSection1\">{body}</div></body></html>"
    )
}

/// A paragraph as Word writes it, with an empty one after it.
fn word_paragraph(text: &str) -> String {
    format!(
        "<p class=\"MsoNormal\"><span style=\"font-size:11.0pt\">{text}<o:p></o:p></span></p>\
         <p class=\"MsoNormal\"><o:p>&nbsp;</o:p></p>"
    )
}

/// The line that says who wrote a quote, as Gmail words it.
fn wrote_line(quoted: &Quoted) -> String {
    let Quoted { name, address, date } = quoted;
    format!("On {date}, {name} &lt;<a href=\"mailto:{address}\">{address}</a>&gt; wrote:")
}

/// The conversation in the shape of every program.
pub fn chains() -> Vec<Chain> {
    vec![
        html_chain(
            "Gmail",
            |body| format!("<div dir=\"ltr\">{body}</div>"),
            |text| format!("<div>{text}</div>"),
            |quoted, body| {
                format!(
                "<br><div class=\"gmail_quote gmail_quote_container\"><div dir=\"ltr\" class=\"gmail_attr\">{}<br></div>\
                 <blockquote class=\"gmail_quote\" style=\"margin:0px 0px 0px 0.8ex;border-left:1px solid rgb(204,204,204)\">\
                 <div dir=\"ltr\">{body}</div></blockquote></div>",
                wrote_line(quoted)
            )
            },
        ),
        html_chain("Outlook for Windows", word_mail, word_paragraph, |quoted, body| {
            format!(
                "<div><div style=\"border:none;border-top:solid #E1E1E1 1.0pt;padding:3.0pt 0in 0in 0in\">\
                 <p class=\"MsoNormal\">{}<o:p></o:p></p></div></div>{body}",
                header_block(quoted, "Sent")
            )
        }),
        html_chain("Outlook for Mac", word_mail, word_paragraph, |quoted, body| {
            format!(
                "<div style=\"border:none;border-top:solid #B5C4DF 1.0pt;padding:3.0pt 0in 0in 0in\">\
                 <p class=\"MsoNormal\" style=\"margin-bottom:12.0pt\"><span style=\"color:black\">{}</span></p></div>\
                 <div>{body}</div>",
                header_block(quoted, "Date")
            )
        }),
        html_chain(
            "Outlook on the web",
            |body| format!("<html><body dir=\"ltr\">{body}</body></html>"),
            |text| format!("<div class=\"elementToProof\" style=\"font-family:Aptos;font-size:12pt\">{text}</div>"),
            |quoted, body| {
                format!(
                    "<div id=\"appendonsend\"></div><hr style=\"display:inline-block;width:98%\" tabindex=\"-1\">\
                     <div id=\"divRplyFwdMsg\" dir=\"ltr\"><font face=\"Calibri, sans-serif\" color=\"#000000\">{}</font>\
                     <div>&nbsp;</div></div><div>{body}</div>",
                    header_block(quoted, "Sent")
                )
            },
        ),
        html_chain(
            "Outlook for iOS",
            |body| format!("<html><body>{body}</body></html>"),
            |text| {
                format!(
                    "<div dir=\"ltr\">{text}</div><div id=\"ms-outlook-mobile-signature\" dir=\"ltr\"><div><br></div>\
                     Sent from <a href=\"https://aka.example/ios\">Outlook for iOS</a></div>"
                )
            },
            |quoted, body| {
                format!(
                    "<div id=\"mail-editor-reference-message-container\" class=\"ms-outlook-mobile-reference-message\">\
                     <hr style=\"display:inline-block;width:98%\" tabindex=\"-1\"><div id=\"divRplyFwdMsg\" dir=\"ltr\">{}\
                     <div>&nbsp;</div></div>{body}</div>",
                    header_block(quoted, "Sent")
                )
            },
        ),
        html_chain(
            "Apple Mail",
            |body| format!("<html><body style=\"overflow-wrap: break-word;\">{body}</body></html>"),
            plain_html,
            |quoted, body| {
                format!(
                    "<br id=\"lineBreakAtBeginningOfMessage\"><div><br><blockquote type=\"cite\"><div>On {}, {} \
                     &lt;{}&gt; wrote:</div><br class=\"Apple-interchange-newline\"><div>{body}</div></blockquote></div><br>",
                    quoted.date, quoted.name, quoted.address
                )
            },
        ),
        html_chain(
            "Thunderbird",
            |body| format!("<html><body>{body}</body></html>"),
            |text| format!("<p>{text}</p>"),
            |quoted, body| {
                format!(
                    "<div class=\"moz-cite-prefix\">On {}, {} wrote:<br></div><blockquote type=\"cite\" \
                     cite=\"mid:1@fair.example\">{body}</blockquote>",
                    quoted.date, quoted.name
                )
            },
        ),
        html_chain(
            "Yahoo",
            |body| format!("<html><body>{body}</body></html>"),
            |text| format!("<div class=\"yahoo-style-wrap\"><div dir=\"ltr\">{text}</div><div><br></div></div>"),
            |quoted, body| {
                format!(
                    "<div id=\"yahoo_quoted_1\" class=\"yahoo_quoted\"><div style=\"font-size:13px;color:#26282a\"><div>\
                     On {}, {} &lt;{}&gt; wrote:</div><div><br></div><div><br></div><div>{body}</div></div></div>",
                    quoted.date, quoted.name, quoted.address
                )
            },
        ),
        html_chain(
            "Proton",
            plain_html,
            |text| format!("<div style=\"font-family: Arial; font-size: 14px;\">{text}</div>"),
            |quoted, body| {
                format!(
                    "<div class=\"protonmail_signature_block protonmail_signature_block-empty\"></div><div \
                     class=\"protonmail_quote\">On {}, {} &lt;{}&gt; wrote:<br><br><blockquote class=\"protonmail_quote\" \
                     type=\"cite\">{body}</blockquote><br></div>",
                    quoted.date, quoted.name, quoted.address
                )
            },
        ),
        Chain {
            program: "plain text with >",
            messages: [
                Body::Text(format!("{FIRST}\n")),
                Body::Text(format!("{SECOND}\n\nOn {}, {} wrote:\n> {FIRST}\n", MIRA.date, MIRA.name)),
                Body::Text(format!(
                    "{ANSWER}\n\nOn {}, {} wrote:\n> {SECOND}\n>\n> On {}, {} wrote:\n>> {FIRST}\n",
                    TOMAS.date, TOMAS.name, MIRA.date, MIRA.name
                )),
            ],
        },
        Chain {
            program: "plain text with a header block",
            messages: [
                Body::Text(format!("{FIRST}\n")),
                Body::Text(format!("{SECOND}\n\n{}{FIRST}\n", plain_block(&MIRA))),
                Body::Text(format!("{ANSWER}\n\n{}{SECOND}\n\n{}{FIRST}\n", plain_block(&TOMAS), plain_block(&MIRA))),
            ],
        },
    ]
}

/// HTML text without an element around it.
fn plain_html(text: &str) -> String {
    text.to_string()
}

/// An "Original Message" rule with a header block, in plain text.
fn plain_block(quoted: &Quoted) -> String {
    format!(
        "-----Original Message-----\nFrom: {} <{}>\nSent: {}\nTo: Anna Berg\nSubject: Re: Stand\n\n",
        quoted.name, quoted.address, quoted.date
    )
}
