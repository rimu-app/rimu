//! What copying as Markdown does with quoted earlier messages: it leaves out
//! what the reading view folds. Every sample is made up.

mod replies;

use pulldown_cmark::{Event, Options, Parser, Tag, TagEnd};
use replies::{chains, Body, ANSWER, FIRST, SECOND};
use rimu_render::{
    missing_quotes, render_html_translated, render_plain_text_marked, translate_plain_text, ContentPolicy, CopiedText,
    CopyOptions, FragmentTranslator, Layout, MatchFinder, OpenQuotes, Quotes, RemoteContent, ShownMail, TrackerList,
    QUOTE_CLOSE, QUOTE_OPEN_PREFIX,
};

/// A mail shown as sent, with its quotes folded.
fn folded() -> ShownMail<'static> {
    ShownMail {
        is_forward: false,
        layout: Layout::AsSent,
        remote_content: RemoteContent::Block,
        matches: None,
        translate: None,
        open: OpenQuotes::Levels(0),
        image_digest: &|_| None,
    }
}

/// The options of a single message.
fn options() -> CopyOptions<'static> {
    CopyOptions { heading_shift: 1, image_name: &|_| None }
}

/// Reads a mail for copying.
fn read(body: &Body, shown: &ShownMail<'_>) -> CopiedText {
    match body {
        Body::Html(html) => CopiedText::from_html(html, &TrackerList::bundled(), shown),
        Body::Text(text) => CopiedText::from_plain_text(text, shown),
    }
}

/// The Markdown of one message that is copied alone.
fn message(body: &Body, shown: &ShownMail<'_>) -> String {
    read(body, shown).to_markdown(&[], &options())
}

/// The Markdown of each message of a conversation, oldest first.
fn conversation(messages: &[(&Body, &ShownMail<'_>)]) -> Vec<String> {
    let read: Vec<CopiedText> = messages.iter().map(|(body, shown)| read(body, shown)).collect();
    let missing = missing_quotes(&read.iter().collect::<Vec<_>>());
    read.iter().zip(&missing).map(|(mail, kept)| mail.to_markdown(kept, &options())).collect()
}

/// The document the reading view shows.
fn view(body: &Body, shown: &ShownMail<'_>) -> String {
    let quotes = Quotes::Fold { is_forward: shown.is_forward };
    match body {
        Body::Html(html) => {
            let trackers = TrackerList::bundled();
            let policy = ContentPolicy {
                remote_content: shown.remote_content,
                trackers: &trackers,
                quotes,
                layout: shown.layout,
            };
            render_html_translated(html, &policy, shown.matches, shown.translate).document
        }
        Body::Text(text) => match shown.translate {
            Some(translate) => render_plain_text_marked(&translate_plain_text(text, translate), shown.matches, quotes),
            None => render_plain_text_marked(text, shown.matches, quotes),
        },
    }
}

/// The words a document shows with the folded quotes at some places open.
fn shown_words(document: &str, open: &[usize]) -> Vec<String> {
    let start = document.find("<body").expect("a body");
    let mut rest = &document[start + document[start..].find('>').expect("the end of its tag") + 1..];
    let mut text = String::new();
    // Whether each quote around the text is open.
    let mut around: Vec<bool> = Vec::new();
    let mut place = 0;
    while let Some(at) = rest.find('<') {
        if around.iter().all(|is_open| *is_open) {
            text.push_str(&rest[..at]);
        }
        rest = &rest[at..];
        if rest.starts_with(QUOTE_OPEN_PREFIX) {
            around.push(open.contains(&place));
            place += 1;
        } else if rest.starts_with(QUOTE_CLOSE) {
            around.pop();
        }
        for raw in ["<style", "<div class=\"rimu-blocked\""] {
            if rest.starts_with(raw) {
                let close = if raw == "<style" { "</style>" } else { "</div></div>" };
                rest = &rest[rest.find(close).expect("its end") + close.len() - 1..];
            }
        }
        rest = &rest[rest.find('>').expect("the end of a tag") + 1..];
        text.push(' ');
    }
    words(&text.replace("&nbsp;", " ").replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&"))
}

/// The words of Markdown, without the names of pictures.
fn markdown_words(markdown: &str) -> Vec<String> {
    let mut text = String::new();
    let mut link = String::new();
    for event in Parser::new_ext(markdown, Options::all().difference(Options::ENABLE_SMART_PUNCTUATION)) {
        match event {
            Event::Text(piece) | Event::Code(piece) => text.push_str(&piece),
            Event::Start(Tag::Link { dest_url, .. }) => link = dest_url.to_string(),
            Event::End(TagEnd::Link) => link.clear(),
            Event::InlineHtml(piece) | Event::Html(piece) => text.push_str(&piece),
            Event::Start(_) | Event::End(_) | Event::SoftBreak | Event::HardBreak | Event::Rule => text.push(' '),
            Event::InlineMath(_) | Event::DisplayMath(_) | Event::FootnoteReference(_) | Event::TaskListMarker(_) => {
                panic!("not written: {markdown}")
            }
        }
    }
    while let Some(start) = text.find("[Image") {
        let end = start + text[start..].find(']').expect("its end");
        text.replace_range(start..=end, " ");
    }
    words(&text)
}

/// The runs of letters and digits in a text, in lower case.
fn words(text: &str) -> Vec<String> {
    let runs = text.split(|c: char| !c.is_alphanumeric()).filter(|run| !run.is_empty());
    runs.map(str::to_lowercase).collect()
}

/// The parts of a chain that a text has.
fn parts_in(markdown: &str) -> Vec<&'static str> {
    [ANSWER, SECOND, FIRST].into_iter().filter(|part| markdown.contains(part)).collect()
}

/// The mail samples of the folding tests.
const FIXTURES: &[(&str, &str)] = &[
    ("outlook_mac", include_str!("fixtures/quotes/outlook_mac.html")),
    ("outlook_windows", include_str!("fixtures/quotes/outlook_windows.html")),
    ("outlook_web", include_str!("fixtures/quotes/outlook_web.html")),
    ("outlook_web_many_recipients", include_str!("fixtures/quotes/outlook_web_many_recipients.html")),
    ("gmail", include_str!("fixtures/quotes/gmail.html")),
    ("gmail_forward", include_str!("fixtures/quotes/gmail_forward.html")),
    ("gmail_reused_message", include_str!("fixtures/quotes/gmail_reused_message.html")),
    ("gmail_inline_reply", include_str!("fixtures/quotes/gmail_inline_reply.html")),
    ("apple_mail", include_str!("fixtures/quotes/apple_mail.html")),
    ("apple_forward", include_str!("fixtures/quotes/apple_forward.html")),
    ("thunderbird", include_str!("fixtures/quotes/thunderbird.html")),
];

/// The samples: the chains, the folding tests' mail, and mail whose folding
/// depends on how it is shown.
fn samples() -> Vec<(String, Body)> {
    let mut samples: Vec<(String, Body)> = Vec::new();
    for chain in chains() {
        for (index, body) in chain.messages.into_iter().enumerate() {
            samples.push((format!("{} {index}", chain.program), body));
        }
    }
    samples.extend(FIXTURES.iter().map(|(name, html)| (name.to_string(), Body::Html(html.to_string()))));
    let quote = "<blockquote type=\"cite\"><div>On 5 Nov 2026, Mira wrote:</div><div>The fair opens at nine.</div></blockquote>";
    let picture = "<img src=\"https://cdn.fair.example/plan.png\" width=\"400\" height=\"300\">";
    let nested =
        "<div class=\"gmail_quote\"><div class=\"gmail_attr\">---------- Forwarded message ---------<br>From: Mira \
                  Chen<br>Date: Monday<br>Subject: Stand</div><div>Nine it is.</div><blockquote class=\"gmail_quote\" \
                  type=\"cite\"><div>When does it open?</div></blockquote></div>";
    for (name, html) in [
        ("a picture below the quote", format!("<div>Fine.</div>{quote}{picture}")),
        ("only a picture above the quote", format!("{picture}{quote}")),
        ("an answer below the quote", format!("{quote}<div>Fine.</div>")),
        ("answers between two quotes", format!("<div>See below.</div>{quote}<div>Yes.</div>{quote}")),
        ("a forward that holds a quote", format!("<div>Please look.</div>{nested}")),
        ("a forward without a note", nested.to_string()),
        ("a hidden line above the quote", format!("<div style=\"display:none\">Preview</div>{quote}")),
        ("two quotes at the end", format!("<div>Fine.</div>{quote}{quote}")),
        ("a table around it all", format!("<table><tr><td><div>Fine.</div>{quote}</td></tr></table>")),
    ] {
        samples.push((name.to_string(), Body::Html(html)));
    }
    for (name, text) in [
        ("plain answers between", "> When?\nAt nine.\n> Where?\nIn the hall.\n"),
        ("plain forward", "Look.\n\n---------- Forwarded message ---------\nFrom: Mira\nDate: Monday\nSubject: Stand\n\nNine.\n\n> When?\n"),
        ("plain forward without a note", "-----Original Message-----\nFrom: Mira\nSent: Monday\nSubject: Stand\n\nNine.\n\n> When?\n"),
    ] {
        samples.push((name.to_string(), Body::Text(text.to_string())));
    }
    samples
}

/// The words the sender hid, which the view as sent holds without showing.
const HIDDEN: &str = "preview";

/// However a mail is shown, the copy has the words the view shows and none
/// of those it folds.
#[test]
fn the_copy_leaves_out_exactly_what_the_view_folds() {
    let louder = |fragments: &[&str]| -> Vec<String> {
        fragments
            .iter()
            .map(|text| text.replace("From:", "Von:").replace("nine", "neun").replace("wrote", "schrieb"))
            .collect()
    };
    let lost = |fragments: &[&str]| -> Vec<String> {
        fragments.iter().map(|text| text.replace("From:", "Mittente").replace("Sent:", "Spedito")).collect()
    };
    let find = |text: &str| text.match_indices("From").map(|(at, word)| at..at + word.len()).collect::<Vec<_>>();
    let texts: [(Option<&FragmentTranslator<'_>>, Option<&MatchFinder<'_>>); 4] =
        [(None, None), (Some(&louder), None), (Some(&lost), None), (None, Some(&find))];
    let mut folds = 0;
    for (name, body) in samples() {
        for is_forward in [false, true] {
            for layout in [Layout::AsSent, Layout::Simplified] {
                for remote_content in [RemoteContent::Block, RemoteContent::Allow] {
                    for (text, (translate, matches)) in texts.into_iter().enumerate() {
                        let shown = |open: &[usize]| ShownMail {
                            is_forward,
                            layout,
                            remote_content,
                            matches,
                            translate,
                            open: OpenQuotes::These(open.to_vec()),
                            image_digest: &|_| None,
                        };
                        let document = view(&body, &shown(&[]));
                        let has_quotes = document.contains(QUOTE_OPEN_PREFIX);
                        folds += usize::from(has_quotes);
                        let choices: &[&[usize]] = if has_quotes { &[&[], &[0], &[1], &[0, 1, 2, 3]] } else { &[&[]] };
                        for open in choices {
                            let mut wanted = shown_words(&document, open);
                            wanted.retain(|word| word != HIDDEN);
                            let copied = message(&body, &shown(open));
                            let how = format!(
                                "{name}, forward {is_forward}, {layout:?}, {remote_content:?}, text {text}, open {open:?}"
                            );
                            assert_eq!(markdown_words(&copied), wanted, "{how}\n{copied}");
                        }
                    }
                }
            }
        }
    }
    assert!(folds > 400, "the samples have folded quotes: {folds}");
}

#[test]
fn a_message_is_copied_without_the_history_the_view_folds() {
    for chain in chains() {
        for layout in [Layout::AsSent, Layout::Simplified] {
            let [first, second, last] = &chain.messages;
            let shown = ShownMail { layout, ..folded() };
            assert_eq!(parts_in(&message(last, &shown)), [ANSWER], "{}", chain.program);
            assert_eq!(parts_in(&message(second, &shown)), [SECOND], "{}", chain.program);
            assert_eq!(parts_in(&message(first, &shown)), [FIRST], "{}", chain.program);
            assert!(!message(last, &shown).contains('>'), "{}: no empty quote", chain.program);
        }
    }
}

#[test]
fn a_message_is_copied_with_the_history_that_is_open() {
    for chain in chains() {
        let last = &chain.messages[2];
        let copy = |open: OpenQuotes| message(last, &ShownMail { open, ..folded() });
        // Proton marks each quote twice.
        let each = if chain.program == "Proton" { 2 } else { 1 };
        for open in [OpenQuotes::Levels(each), OpenQuotes::These((0..each).collect())] {
            let one = copy(open);
            assert_eq!(parts_in(&one), [ANSWER, SECOND], "{}", chain.program);
            assert!(one.contains(&format!("> {SECOND}")), "{}: {one}", chain.program);
        }
        for open in [OpenQuotes::Levels(usize::MAX), OpenQuotes::These((0..2 * each).collect())] {
            let all = copy(open);
            assert_eq!(parts_in(&all), [ANSWER, SECOND, FIRST], "{}", chain.program);
            assert!(all.contains(&format!("> > {FIRST}")), "{}: {all}", chain.program);
        }
        let inner = copy(OpenQuotes::These((each..2 * each).collect()));
        assert_eq!(parts_in(&inner), [ANSWER], "{}: open inside a closed one does not show", chain.program);
    }
}

#[test]
fn a_conversation_says_every_message_once() {
    for chain in chains() {
        let shown = folded();
        let [first, second, last] = &chain.messages;
        let whole = conversation(&[(first, &shown), (second, &shown), (last, &shown)]);
        assert_eq!(whole.iter().map(|text| parts_in(text)).collect::<Vec<_>>(), [[FIRST], [SECOND], [ANSWER]]);

        let without_first = conversation(&[(second, &shown), (last, &shown)]);
        assert_eq!(parts_in(&without_first[0]), [SECOND, FIRST], "{}", chain.program);
        assert!(without_first[0].contains(&format!("> {FIRST}")), "{}: {}", chain.program, without_first[0]);
        assert_eq!(parts_in(&without_first[1]), [ANSWER], "{}: kept once", chain.program);

        let without_second = conversation(&[(first, &shown), (last, &shown)]);
        assert_eq!(parts_in(&without_second[1]), [ANSWER, SECOND], "{}", chain.program);
        let alone = conversation(&[(last, &shown)]);
        assert_eq!(parts_in(&alone[0]), [ANSWER, SECOND, FIRST], "{}", chain.program);
    }
}

#[test]
fn a_conversation_is_copied_with_the_history_that_is_open() {
    for chain in chains() {
        let (closed, open) = (folded(), ShownMail { open: OpenQuotes::Levels(usize::MAX), ..folded() });
        let [first, second, last] = &chain.messages;
        let copied = conversation(&[(first, &closed), (second, &closed), (last, &open)]);
        assert_eq!(parts_in(&copied[1]), [SECOND], "{}", chain.program);
        assert_eq!(parts_in(&copied[2]), [ANSWER, SECOND, FIRST], "{}", chain.program);
        // What is open further down is in the copy already.
        let copied = conversation(&[(second, &closed), (last, &open)]);
        assert_eq!(parts_in(&copied[0]), [SECOND], "{}", chain.program);
    }
}

/// A quote that says more than the message is kept, once.
#[test]
fn a_changed_quote_is_kept_once_in_a_conversation() {
    let warned = |body: &Body| match body {
        Body::Html(html) => Body::Html(html.replacen(FIRST, &format!("Careful, external mail. {FIRST}"), 1)),
        Body::Text(text) => Body::Text(text.replacen(FIRST, &format!("Careful, external mail. {FIRST}"), 1)),
    };
    for chain in chains() {
        let shown = folded();
        let [first, second, last] = &chain.messages;
        let (second, last) = (warned(second), warned(last));
        let copied = conversation(&[(first, &shown), (&second, &shown), (&last, &shown)]);
        let has_warning: Vec<bool> = copied.iter().map(|text| text.contains("Careful")).collect();
        assert_eq!(has_warning, [false, true, false], "{}", chain.program);
        assert!(!message(&last, &shown).contains("Careful"), "{}", chain.program);
    }
}

/// Quotes are compared as they were written, whatever language is shown.
#[test]
fn a_translated_conversation_says_every_message_once() {
    let translate = |fragments: &[&str]| -> Vec<String> {
        let words =
            [("fair opens at nine", "Messe beginnt um neun"), ("Monday is fine", "Montag passt"), ("From:", "Von:")];
        let one = |text: &&str| words.iter().fold(text.to_string(), |text, (from, to)| text.replace(from, to));
        fragments.iter().map(one).collect()
    };
    for chain in chains() {
        let (original, translated) = (folded(), ShownMail { translate: Some(&translate), ..folded() });
        let [first, second, last] = &chain.messages;
        let copied = conversation(&[(first, &original), (second, &original), (last, &translated)]);
        assert!(copied[2].starts_with("Montag passt."), "{}: {}", chain.program, copied[2]);
        assert!(!copied[2].contains('>'), "{}: {}", chain.program, copied[2]);
        let copied = conversation(&[(second, &original), (last, &translated)]);
        assert!(copied[0].contains(FIRST) && !copied[1].contains("neun"), "{}: {copied:?}", chain.program);
    }
}

/// Where a translation is folded otherwise than the original, a quote is not
/// taken for a message of the conversation.
#[test]
fn a_quote_that_cannot_be_compared_is_kept() {
    let quote = |header: &str| {
        Body::Html(format!(
            "<div>Fine.</div><div><p>{header} Mira<br>Sent: Monday<br>Subject: Stand</p><p>{FIRST}</p></div>"
        ))
    };
    let translate = |fragments: &[&str]| -> Vec<String> {
        fragments.iter().map(|text| text.replace("Afzender", "From:")).collect()
    };
    let translated = ShownMail { translate: Some(&translate), ..folded() };
    let mail = quote("Afzender");
    assert_eq!(message(&mail, &translated), "Fine.");
    let other = Body::Html("<div>Another message.</div>".to_string());
    let copied = conversation(&[(&other, &folded()), (&mail, &translated)]);
    assert!(copied[1].contains(&format!("> {FIRST}")), "{}", copied[1]);
}

/// The quoted text has to stand in the other message in one piece.
#[test]
fn a_quote_without_a_word_of_the_message_is_kept() {
    let first = Body::Text("We must not ship on Friday.\n".to_string());
    let reply = |quoted: &str| Body::Text(format!("Agreed.\n\nOn 5 Nov 2026, Alex wrote:\n{quoted}\n"));
    let copied = |quoted: &str| conversation(&[(&first, &folded()), (&reply(quoted), &folded())])[1].clone();
    for changed in ["> We must\n> ship on Friday.", "> We must ship on Friday.", "> ship on Friday."] {
        assert!(copied(changed).contains("ship on Friday."), "{changed}");
    }
    assert_eq!(copied("> We must not\n> ship on Friday."), "Agreed.");
}

/// A quoted picture without words is known by the picture.
#[test]
fn a_quoted_picture_is_kept_once_in_a_conversation() {
    let mail = |answer: &str, source: &str| {
        Body::Html(format!(
            "<div>{answer}</div><blockquote type=\"cite\"><div>On 5 Nov 2026, Mira wrote:</div>\
             <img src=\"{source}\" alt=\"{source}\"></blockquote>"
        ))
    };
    // The mails hold the same picture as `west@a` and `west@b`.
    let digest = |id: &str| id.split_once('@').map(|(picture, _)| picture.to_string()).filter(|_| id != "gone@x");
    let shown = ShownMail { image_digest: &digest, ..folded() };
    let has_second = |one: &str, two: &str| {
        let copied = conversation(&[(&mail("Fine.", one), &shown), (&mail("Thanks.", two), &shown)]);
        assert!(copied[0].contains("[Image"), "{}", copied[0]);
        assert!(copied[1].starts_with("Thanks."), "{}", copied[1]);
        copied[1].contains("[Image")
    };
    for (one, two, are_same) in [
        ("cid:west@a", "cid:west@b", true),
        ("cid:west@a", "cid:east@b", false),
        ("cid:gone@x", "cid:gone@x", true),
        ("cid:gone@x", "cid:west@a", false),
        ("https://cdn.fair.example/west.png", "https://cdn.fair.example/west.png", true),
        ("https://cdn.fair.example/west.png", "https://cdn.fair.example/east.png", false),
        ("https://cdn.fair.example/w.png", "https://ci3.proxy.example/x=s0#https://cdn.fair.example/w.png", true),
    ] {
        assert_eq!(has_second(one, two), !are_same, "{one} and {two}");
    }
    let open = ShownMail { open: OpenQuotes::Levels(1), ..folded() };
    let open = ShownMail { image_digest: &digest, ..open };
    let copied = conversation(&[(&mail("Fine.", "cid:west@a"), &shown), (&mail("Thanks.", "cid:east@b"), &open)]);
    assert!(copied.iter().all(|mail| mail.contains("[Image")), "{copied:?}");
}

/// A quote whose pictures changed places says something else.
#[test]
fn pictures_that_changed_places_are_kept() {
    let plan = |entrance: &str, exit: &str| {
        format!("<p>Entrance <img src=\"cid:{entrance}\"></p><p>Exit</p><p><img src=\"cid:{exit}\"></p>")
    };
    let digest = |id: &str| id.split_once('@').map(|(picture, _)| picture.to_string());
    let shown = ShownMail { image_digest: &digest, ..folded() };
    let first = Body::Html(plan("west@a", "east@a"));
    let has_plan = |entrance: &str, exit: &str| {
        let quote = plan(entrance, exit);
        let reply = Body::Html(format!("<div>Updated.</div><blockquote type=\"cite\">{quote}</blockquote>"));
        let copied = conversation(&[(&first, &shown), (&reply, &shown)]);
        assert!(copied[1].starts_with("Updated."), "{}", copied[1]);
        copied[1].contains("Entrance")
    };
    assert!(!has_plan("west@b", "east@b"), "the same");
    for (entrance, exit) in [("east@b", "west@b"), ("east@b", "east@b"), ("west@b", "west@b"), ("west@b", "north@b")] {
        assert!(has_plan(entrance, exit), "{entrance}, {exit}");
    }
    let without_exit = "<p>Entrance <img src=\"cid:west@b\"></p><p>Exit</p>";
    let reply = Body::Html(format!("<div>Updated.</div><blockquote type=\"cite\">{without_exit}</blockquote>"));
    let copied = conversation(&[(&first, &shown), (&reply, &shown)]);
    assert!(copied[1].contains("Exit"), "one left out: {}", copied[1]);
}
