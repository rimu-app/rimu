//! Quoted earlier messages are folded behind a button, for the reply chains
//! real mail programs write: Outlook (Mac, Windows, web), Gmail, Apple Mail
//! and Thunderbird. Forwards and answers written between quoted lines stay
//! as they are.
//!
//! The fixtures are modelled on mail from those programs, with invented
//! names and text. They are also loaded by the macOS app's tests.

use rimu_render::{
    render_html, render_html_marked, render_plain_text_marked, ContentPolicy, Layout, Quotes, RemoteContent,
    TrackerList, BASE_STYLE, QUOTE_CLOSE, QUOTE_OPEN_PREFIX, QUOTE_OPEN_SUFFIX, QUOTE_OPEN_SUFFIX_SHOWN,
};

const OUTLOOK_MAC: &str = include_str!("fixtures/quotes/outlook_mac.html");
const OUTLOOK_WINDOWS: &str = include_str!("fixtures/quotes/outlook_windows.html");
const OUTLOOK_WEB: &str = include_str!("fixtures/quotes/outlook_web.html");
const OUTLOOK_WEB_MANY_RECIPIENTS: &str = include_str!("fixtures/quotes/outlook_web_many_recipients.html");
const GMAIL: &str = include_str!("fixtures/quotes/gmail.html");
const GMAIL_FORWARD: &str = include_str!("fixtures/quotes/gmail_forward.html");
const GMAIL_REUSED_MESSAGE: &str = include_str!("fixtures/quotes/gmail_reused_message.html");
const GMAIL_INLINE_REPLY: &str = include_str!("fixtures/quotes/gmail_inline_reply.html");
const APPLE_MAIL: &str = include_str!("fixtures/quotes/apple_mail.html");
const APPLE_FORWARD: &str = include_str!("fixtures/quotes/apple_forward.html");
const THUNDERBIRD: &str = include_str!("fixtures/quotes/thunderbird.html");

/// Renders `html` as sent with the given quote handling and returns the `<body>` part.
fn body_with(html: &str, quotes: Quotes) -> String {
    body_in(html, quotes, Layout::AsSent)
}

/// Renders `html` with the given quote handling and layout and returns the `<body>` part.
fn body_in(html: &str, quotes: Quotes, layout: Layout) -> String {
    let policy =
        ContentPolicy { remote_content: RemoteContent::Block, trackers: &TrackerList::bundled(), quotes, layout };
    let document = render_html(html, &policy).document;
    let tag = document.find("<body").expect("body");
    let start = tag + document[tag..].find('>').expect("body tag end") + 1;
    document[start..].to_string()
}

/// Renders `html` as a reply with its quotes folded.
fn folded(html: &str) -> String {
    body_with(html, Quotes::Fold { is_forward: false })
}

/// Renders `html` with its quotes left alone.
fn kept(html: &str) -> String {
    body_with(html, Quotes::Keep)
}

/// The text of a piece of HTML: tags and `<style>` text removed, entities
/// for `<`, `>`, `&` and the no-break space decoded, white space collapsed.
fn text_of(html: &str) -> String {
    let mut out = String::new();
    let mut rest = html;
    while let Some(open) = rest.find('<') {
        out.push_str(&rest[..open]);
        out.push(' ');
        let tag = &rest[open..];
        let end = tag.find('>').map_or(tag.len(), |i| i + 1);
        rest = if tag.starts_with("<style") { tag.find("</style>").map_or("", |i| &tag[i + 8..]) } else { &tag[end..] };
    }
    out.push_str(rest);
    let decoded = out.replace("&nbsp;", " ").replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&");
    decoded.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// One folded quote of a rendered body.
#[derive(Debug)]
struct Folded {
    /// Its level: 1 is the message being answered.
    level: u32,
    /// Whether it starts open.
    shown: bool,
    /// The text inside it, deeper quotes included.
    text: String,
}

/// The folded quotes of a rendered body, in order.
fn quotes_in(body: &str) -> Vec<Folded> {
    let mut found = Vec::new();
    for (start, _) in body.match_indices(QUOTE_OPEN_PREFIX) {
        let after = &body[start + QUOTE_OPEN_PREFIX.len()..];
        let digits: String = after.chars().take_while(char::is_ascii_digit).collect();
        let rest = &after[digits.len()..];
        let shown = rest.starts_with(QUOTE_OPEN_SUFFIX_SHOWN);
        assert!(shown || rest.starts_with(QUOTE_OPEN_SUFFIX), "unexpected opening: {}", &rest[..rest.len().min(120)]);
        // Walk to the matching closing tag.
        let mut depth = 1;
        let mut at = start + 1;
        let end = loop {
            let open = body[at..].find("<details").map(|i| at + i);
            let close = body[at..].find(QUOTE_CLOSE).map(|i| at + i).expect("a closing tag");
            match open {
                Some(open) if open < close => {
                    depth += 1;
                    at = open + 1;
                }
                _ => {
                    depth -= 1;
                    at = close + 1;
                    if depth == 0 {
                        break close;
                    }
                }
            }
        };
        found.push(Folded { level: digits.parse().expect("a level"), shown, text: text_of(&body[start..end]) });
    }
    found
}

/// The text a reader sees with every quote closed.
fn visible_text(body: &str) -> String {
    match body.find(QUOTE_OPEN_PREFIX) {
        Some(start) => {
            let mut depth = 0;
            let mut at = start;
            loop {
                let open = body[at..].find("<details").map(|i| at + i);
                let close = body[at..].find(QUOTE_CLOSE).map(|i| at + i).expect("a closing tag");
                match open {
                    Some(open) if open < close => {
                        depth += 1;
                        at = open + 1;
                    }
                    _ => {
                        depth -= 1;
                        at = close + QUOTE_CLOSE.len();
                        if depth == 0 {
                            break;
                        }
                    }
                }
            }
            format!("{} {}", text_of(&body[..start]), visible_text(&body[at..])).trim().to_string()
        }
        None => text_of(body),
    }
}

/// The body with everything the folding added taken out again.
fn unfolded(body: &str) -> String {
    let mut out = body.replace(QUOTE_CLOSE, "");
    for level in 1..=9 {
        out = out.replace(&format!("{QUOTE_OPEN_PREFIX}{level}{QUOTE_OPEN_SUFFIX}"), "");
        out = out.replace(&format!("{QUOTE_OPEN_PREFIX}{level}{QUOTE_OPEN_SUFFIX_SHOWN}"), "");
    }
    out
}

/// Asserts the levels and first words of a body's folded quotes.
fn assert_quotes(body: &str, expected: &[(u32, &str)]) {
    let found = quotes_in(body);
    let seen: Vec<(u32, &str)> = found.iter().map(|q| (q.level, q.text.as_str())).collect();
    assert_eq!(found.len(), expected.len(), "{seen:#?}");
    for (quote, (level, start)) in found.iter().zip(expected) {
        assert_eq!(quote.level, *level, "{seen:#?}");
        assert!(quote.text.starts_with(start), "expected {start:?} at the start of {:?}", quote.text);
        assert!(!quote.shown, "quotes start closed");
    }
}

#[test]
fn folding_only_adds_the_wrappers() {
    for fixture in [
        OUTLOOK_MAC,
        OUTLOOK_WINDOWS,
        OUTLOOK_WEB,
        OUTLOOK_WEB_MANY_RECIPIENTS,
        GMAIL,
        GMAIL_FORWARD,
        GMAIL_INLINE_REPLY,
        APPLE_MAIL,
        APPLE_FORWARD,
        THUNDERBIRD,
    ] {
        let body = folded(fixture);
        assert_eq!(unfolded(&body), kept(fixture));
        assert_eq!(body.matches("<details").count(), body.matches(QUOTE_CLOSE).count());
        assert!(!kept(fixture).contains("rimu-quote"));
    }
}

#[test]
fn outlook_for_mac_chain_folds_from_each_header_block() {
    let body = folded(OUTLOOK_MAC);
    assert_quotes(
        &body,
        &[(1, "From: (Northwind) Lena Fischer <lena@northwind.example> Date: Tuesday"), (2, "From: Omar Haddad")],
    );
    let visible = visible_text(&body);
    assert!(visible.contains("I would start with the pooled plan"), "{visible}");
    assert!(visible.ends_with("Omar"), "{visible}");
    for hidden in ["From:", "CAUTION", "Could you confirm", "here are the two data plans"] {
        assert!(!visible.contains(hidden), "{hidden:?} should be folded: {visible}");
    }
    let quotes = quotes_in(&body);
    assert!(quotes[0].text.contains("CAUTION: EXTERNAL email"));
    assert!(quotes[0].text.contains("Could you confirm"));
    assert!(quotes[1].text.ends_with("pooled and per-device."));
}

#[test]
fn outlook_for_windows_chain_has_one_level_per_message() {
    let body = folded(OUTLOOK_WINDOWS);
    assert_quotes(
        &body,
        &[
            (1, "From: Tomás Ruiz <tomas@ruiz.example> Sent: 08 December 2026 14:02"),
            (2, "From: Ingrid Olsen <ingrid@fjordworks.example> Sent: 08 December 2026 11:40"),
            (3, "From: Tomás Ruiz <tomas@ruiz.example> Sent: 07 December 2026 17:15"),
        ],
    );
    assert_eq!(visible_text(&body), "Works for me, Thursday at ten. Ingrid");
    let quotes = quotes_in(&body);
    assert!(quotes[0].text.contains("Could we move it to Thursday morning instead?"));
    assert!(quotes[1].text.starts_with("From: Ingrid"));
    assert!(quotes[2].text.ends_with("When can we come by to see the new line?"));
}

#[test]
fn outlook_on_the_web_folds_the_rule_with_the_header() {
    let body = folded(OUTLOOK_WEB);
    assert_quotes(&body, &[(1, "From: Kofi Mensah <kofi@harborlegal.example> Sent: Monday, December 7, 2026")]);
    assert!(body.contains(&format!("{QUOTE_OPEN_PREFIX}1{QUOTE_OPEN_SUFFIX}<hr")), "{body}");
    assert_eq!(visible_text(&body), "The contract draft is attached, comments are welcome until Friday.");
}

/// Outlook links every address, so a long Cc line puts dozens of pieces of
/// text between `From:` and `Subject:`. The header block is known by its
/// lines, however many people they name.
#[test]
fn outlook_header_with_many_linked_recipients_is_folded() {
    let body = folded(OUTLOOK_WEB_MANY_RECIPIENTS);
    assert_quotes(&body, &[(1, "From: Kofi Mensah < kofi@harborlegal.example > Sent: Monday, December 7, 2026")]);
    assert!(body.contains(&format!("{QUOTE_OPEN_PREFIX}1{QUOTE_OPEN_SUFFIX}<hr")), "{body}");
    assert_eq!(visible_text(&body), "The samples left our warehouse this morning. Best regards, Aiko Tanaka");
}

/// The forwarded message itself stays open when its header names many people.
#[test]
fn a_forward_with_many_linked_recipients_is_not_folded() {
    let body = body_with(OUTLOOK_WEB_MANY_RECIPIENTS, Quotes::Fold { is_forward: true });
    assert_eq!(body, kept(OUTLOOK_WEB_MANY_RECIPIENTS));
    let named = OUTLOOK_WEB_MANY_RECIPIENTS.replace("<b>From:</b>", "Forwarded message<br><b>From:</b>");
    assert_eq!(folded(&named), kept(&named));
}

/// The sender's own text may use the words of a header block: labels lines
/// apart, or in the middle of a line, do not make one.
#[test]
fn own_text_with_header_words_is_not_folded() {
    let links = "<a href=\"https://fair.example\">stand</a> and ".repeat(20);
    let lines = "<div>One more line about the stand.</div>".repeat(24);
    for html in [
        format!("<p>Hello</p><div>From: the station, walk past {links}</div>{lines}<div>Date: Monday</div><div>Subject: open</div>"),
        format!("<p>Hello</p><div>From: the {links}<b>date:</b> Monday, <b>subject:</b> open</div><p>Bye</p>"),
    ] {
        assert_eq!(folded(&html), kept(&html));
    }
}

/// The sender's own plan can have "From", "Date" and "Subject" lines. What is
/// between them names no people, so it is no header block.
#[test]
fn own_lines_with_header_labels_and_other_text_between_are_not_folded() {
    let links: Vec<String> =
        (1..=13).map(|i| format!("<a href=\"https://transit.example/{i}\">Route {i}</a>")).collect();
    let (links, listed) = (links.join(", "), links.join("; "));
    let contacts: Vec<String> = (1..=13)
        .map(|i| format!("Route {i} &lt;<a href=\"mailto:r{i}@transit.example\">r{i}@transit.example</a>&gt;"))
        .collect();
    let contacts = contacts.join("; ");
    let ending = "<p>Date: Monday</p><p>Subject: Planning the new routes</p><p>Please bring your route map.</p>";
    for between in [
        format!("<p>{links}</p>"),
        format!("<p>To: {links}</p>"),
        format!("<p>To: the fair</p><p>{links}</p>"),
        format!("<p>{listed}</p>"),
        format!("<p>To: {listed}</p>"),
        format!("<p>{contacts}</p>"),
    ] {
        let html = format!("<p>Here is the meeting plan.</p><p>From: Central Station</p>{between}{ending}");
        for layout in [Layout::AsSent, Layout::Simplified] {
            let quotes = Quotes::Fold { is_forward: false };
            assert_eq!(body_in(&html, quotes, layout), body_in(&html, Quotes::Keep, layout), "{html}");
        }
    }
    let sentences: String = (1..=7)
        .map(|i| format!("For route {i}, email route{i}@transit.example with accessibility questions.\n"))
        .collect();
    let names = "Route 1;\nRoute 2;\nRoute 3;\nRoute 4;\nRoute 5;\nRoute 6;\nRoute 7\n".to_string();
    for (first, routes) in [("", &sentences), ("To: the fair\n", &sentences), ("", &names), ("To: the fair;\n", &names)]
    {
        let text = format!(
            "Here is the meeting plan.\n\nFrom: Central Station\n{first}{routes}Date: Monday\nSubject: Planning the new routes\n\nPlease bring your route map.\n"
        );
        assert_eq!(plain(&text, FOLD), plain(&text, Quotes::Keep), "{text}");
    }
}

#[test]
fn gmail_chain_folds_each_nested_quote() {
    let body = folded(GMAIL);
    assert_quotes(
        &body,
        &[(1, "On Tue, Dec 8, 2026 at 3:14 PM Ravi Patel"), (2, "On Tue, Dec 8, 2026 at 1:02 PM Dana Lee")],
    );
    assert_eq!(visible_text(&body), "Sounds good, I will book the room for six. Dana");
    assert!(quotes_in(&body)[0].text.contains("Six people in total"));
}

/// A new mail written in Gmail on top of an earlier one (a forward or reply
/// whose "wrote" line and quote bar the sender deleted) keeps Gmail's
/// `gmail_quote` wrappers around the sender's own text. Nothing in it is a
/// quoted message, so nothing is folded.
#[test]
fn gmail_wrappers_without_a_wrote_line_or_quote_bar_are_not_folded() {
    assert_eq!(folded(GMAIL_REUSED_MESSAGE), kept(GMAIL_REUSED_MESSAGE));
    assert!(visible_text(&folded(GMAIL_REUSED_MESSAGE)).contains("Kindly send the headcount"));
}

#[test]
fn apple_mail_chain_folds_each_nested_quote() {
    let body = folded(APPLE_MAIL);
    assert_quotes(&body, &[(1, "On 8 Dec 2026, at 16:20, Felix Braun"), (2, "On 8 Dec 2026, at 12:05, Nora Quinn")]);
    assert_eq!(visible_text(&body), "The second proof looks right, please print it. Nora");
}

#[test]
fn thunderbird_reply_folds_the_wrote_line_with_the_quote() {
    let body = folded(THUNDERBIRD);
    assert_quotes(&body, &[(1, "On 08/12/2026 09:30, Maya Cohen wrote: Can we do the handover on Friday?")]);
    assert_eq!(visible_text(&body), "Friday works, see you at the depot. Sven");
}

#[test]
fn forwards_are_not_folded() {
    for fixture in [GMAIL_FORWARD, APPLE_FORWARD] {
        assert_eq!(folded(fixture), kept(fixture));
    }
}

#[test]
fn a_forward_keeps_its_first_message_and_folds_the_rest() {
    let body = body_with(OUTLOOK_WINDOWS, Quotes::Fold { is_forward: true });
    assert_quotes(&body, &[(1, "From: Ingrid Olsen"), (2, "From: Tomás Ruiz <tomas@ruiz.example> Sent: 07 December")]);
    assert!(visible_text(&body).contains("Could we move it to Thursday morning instead?"));
}

#[test]
fn answers_between_quoted_lines_are_not_folded() {
    assert_eq!(folded(GMAIL_INLINE_REPLY), kept(GMAIL_INLINE_REPLY));
}

#[test]
fn german_outlook_header_is_recognised() {
    let html = "<div class=\"WordSection1\"><p>Passt, danke.</p><div><div style=\"border-top:solid #E1E1E1 1.0pt\">\
                <p><b>Von:</b> Jonas Weber &lt;jonas@werk.example&gt;<br><b>Gesendet:</b> Dienstag, 8. Dezember 2026 09:00<br>\
                <b>An:</b> Lea Braun<br><b>Betreff:</b> AW: Termin</p></div></div><p>Geht Mittwoch?</p></div>";
    let body = folded(html);
    assert_quotes(&body, &[(1, "Von: Jonas Weber")]);
    assert_eq!(visible_text(&body), "Passt, danke.");
}

#[test]
fn mail_cannot_forge_a_folded_quote() {
    let html = "<p>new</p><details class=\"rimu-quote\" data-rimu-level=\"1\" open><summary>x</summary>old</details>";
    let body = folded(html);
    assert!(!body.contains("data-rimu-level"), "{body}");
    assert!(quotes_in(&body).is_empty());
}

#[test]
fn a_quote_holding_a_search_match_starts_open() {
    let find = |text: &str| text.match_indices("seats").map(|(i, m)| i..i + m.len()).collect::<Vec<_>>();
    let policy = ContentPolicy {
        remote_content: RemoteContent::Block,
        trackers: &TrackerList::bundled(),
        quotes: Quotes::Fold { is_forward: false },
        layout: Layout::AsSent,
    };
    let document = render_html_marked(GMAIL, &policy, Some(&find)).document;
    let quotes = quotes_in(&document);
    assert_eq!(quotes.iter().map(|q| (q.level, q.shown)).collect::<Vec<_>>(), [(1, true), (2, true)]);
    let other = |text: &str| text.match_indices("remote").map(|(i, m)| i..i + m.len()).collect::<Vec<_>>();
    let document = render_html_marked(GMAIL, &policy, Some(&other)).document;
    let quotes = quotes_in(&document);
    assert_eq!(quotes.iter().map(|q| (q.level, q.shown)).collect::<Vec<_>>(), [(1, true), (2, false)]);
}

#[test]
fn the_markup_the_app_looks_for_is_stable() {
    assert_eq!(QUOTE_OPEN_PREFIX, "<details class=\"rimu-quote\" data-rimu-level=\"");
    assert_eq!(
        QUOTE_OPEN_SUFFIX,
        "\"><summary class=\"rimu-quote-toggle\" title=\"Show Quoted Text\"><span></span><span></span><span></span></summary>"
    );
    assert_eq!(
        QUOTE_OPEN_SUFFIX_SHOWN,
        "\" open><summary class=\"rimu-quote-toggle\" title=\"Hide Quoted Text\"><span></span><span></span><span></span></summary>"
    );
    assert_eq!(QUOTE_CLOSE, "</details>");
}

#[test]
fn base_style_draws_the_button_as_the_designed_pill() {
    let (light, dark) = BASE_STYLE.split_once("@media (prefers-color-scheme:dark){").expect("dark block");
    for needle in [
        "details[data-rimu-level]{margin:14px 0}",
        "details[data-rimu-level]>summary{display:flex;",
        "details[data-rimu-level][open]>summary{margin-bottom:16px}",
        "width:30px;height:16px;",
        "border-radius:4px;",
        "background:var(--rimu-bg-inset,#e4ebf1);",
        "details[data-rimu-level]>summary::-webkit-details-marker{display:none}",
        "details[data-rimu-level]>summary>span{width:3px;height:3px;border-radius:50%;background:var(--rimu-text-secondary,#4d6071)}",
        "@media print{details[data-rimu-level]>summary{display:none}}",
    ] {
        assert!(light.contains(needle), "missing {needle:?}");
    }
    assert!(dark.contains("details[data-rimu-level]>summary{background:var(--rimu-bg-inset,#1c2631)}"));
    assert!(dark.contains("details[data-rimu-level]>summary>span{background:var(--rimu-text-secondary,#9dafbf)}"));
}

/// The inside of the plain-text wrapper of a rendered document.
fn plain(text: &str, quotes: Quotes) -> String {
    let document = render_plain_text_marked(text, None, quotes);
    let start = document.find("<div class=\"rimu-plain\"").expect("wrapper");
    let start = start + document[start..].find('>').expect("wrapper end") + 1;
    let end = document.rfind("</div>").expect("wrapper close");
    document[start..end].to_string()
}

const FOLD: Quotes = Quotes::Fold { is_forward: false };

#[test]
fn plain_text_folds_the_quoted_lines_at_the_end() {
    let text = "Friday works.\n\nSven\n\nOn 08/12/2026 09:30, Maya Cohen wrote:\n> Can we do Friday?\n>\n> On 07/12/2026, Sven wrote:\n>> When do you want the handover?\n";
    let body = plain(text, FOLD);
    assert_eq!(
        body,
        format!(
            "Friday works.\n\nSven\n\n{QUOTE_OPEN_PREFIX}1{QUOTE_OPEN_SUFFIX}On 08/12/2026 09:30, Maya Cohen wrote:\n&gt; Can we do Friday?\n&gt;\n\
             {QUOTE_OPEN_PREFIX}2{QUOTE_OPEN_SUFFIX}&gt; On 07/12/2026, Sven wrote:\n&gt;&gt; When do you want the handover?\n{QUOTE_CLOSE}{QUOTE_CLOSE}"
        )
    );
    assert_eq!(unfolded(&body), plain(text, Quotes::Keep));
}

#[test]
fn plain_text_folds_from_an_outlook_header() {
    let text = "Thursday at ten.\n\n-----Original Message-----\nFrom: Tomás Ruiz <tomas@ruiz.example>\nSent: 08 December 2026 14:02\nTo: Ingrid Olsen\nSubject: RE: Site visit\n\nCould we move it?\n\nFrom: Ingrid Olsen <ingrid@fjordworks.example>\nSent: 08 December 2026 11:40\nTo: Tomás Ruiz\nSubject: RE: Site visit\n\nWednesday is free.\n";
    let body = plain(text, FOLD);
    let quotes = quotes_in(&body);
    assert_eq!(quotes.iter().map(|q| q.level).collect::<Vec<_>>(), [1, 2]);
    assert!(quotes[0].text.starts_with("-----Original Message----- From: Tomás"));
    assert!(quotes[1].text.starts_with("From: Ingrid Olsen"));
    assert_eq!(visible_text(&body), "Thursday at ten.");
    assert_eq!(unfolded(&body), plain(text, Quotes::Keep));
}

/// A long Cc list is wrapped over many lines of a plain-text header block.
#[test]
fn plain_text_folds_a_header_with_a_wrapped_recipient_list() {
    let cc: Vec<String> = (1..=12).map(|i| format!("Guest {i} <guest{i}@fair.example>")).collect();
    let header = format!(
        "From: Kofi Mensah <kofi@harborlegal.example>\nSent: Monday\nTo: Aiko Tanaka\nCc: {}\nSubject: Samples",
        cc.join(";\n ")
    );
    let text = format!("They left today.\n\n{header}\n\nWhen will they ship?\n");
    let body = plain(&text, FOLD);
    assert_eq!(quotes_in(&body).iter().map(|q| q.level).collect::<Vec<_>>(), [1]);
    assert_eq!(visible_text(&body), "They left today.");
    assert_eq!(plain(&text, Quotes::Fold { is_forward: true }), plain(&text, Quotes::Keep));
}

#[test]
fn plain_text_with_an_answer_below_the_quote_is_not_folded() {
    for text in [
        "On Monday Maya wrote:\n> Can we do Friday?\n\nYes.\n",
        "> Can we do Friday?\n\nYes.\n\n> And Saturday?\n\nNo.\n",
        "Just a note.\n",
        "---------- Forwarded message ---------\nFrom: Ravi\nDate: Tue\nSubject: Plan\n\nThe agenda.\n",
        "> only quoted\n> lines\n",
    ] {
        assert_eq!(plain(text, FOLD), plain(text, Quotes::Keep), "{text:?}");
    }
}

#[test]
fn plain_text_quote_holding_a_search_match_starts_open() {
    let find = |text: &str| text.match_indices("Friday").map(|(i, m)| i..i + m.len()).collect::<Vec<_>>();
    let document = render_plain_text_marked("Yes.\n\nOn Monday Maya wrote:\n> Can we do Friday?\n", Some(&find), FOLD);
    assert!(document.contains(&format!(
        "Yes.\n\n{QUOTE_OPEN_PREFIX}1{QUOTE_OPEN_SUFFIX_SHOWN}On Monday Maya wrote:\n&gt; Can we do <mark class=\"rimu-match\">Friday</mark>?\n{QUOTE_CLOSE}"
    )));
}
