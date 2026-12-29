//! Received mail as Markdown for the clipboard, in the shapes mail programs
//! send it.

use pulldown_cmark::{Event, Options, Parser, Tag};
use rimu_render::{CopiedText, CopyOptions, TrackerList};

/// The bundled tracker list.
fn trackers() -> std::sync::Arc<TrackerList> {
    TrackerList::bundled()
}

/// The options of a single message, whose inline image `plan@x` is `plan.png`.
fn options() -> CopyOptions<'static> {
    CopyOptions {
        heading_shift: 1,
        image_name: &|id| (id == "plan@x").then(|| "plan.png".to_string()),
        translate: None,
    }
}

/// An HTML mail that is not a forward.
fn html(body: &str) -> CopiedText {
    CopiedText::from_html(body, &trackers(), false)
}

/// A plain-text mail that is not a forward.
fn plain(text: &str) -> CopiedText {
    CopiedText::from_plain_text(text, false)
}

/// The Markdown of an HTML mail that is alone in its conversation.
fn alone(body: &str) -> String {
    html(body).to_markdown(&[], &options())
}

#[test]
fn text_keeps_its_formatting() {
    assert_eq!(
        alone(
            "<h1>Plan</h1><h2>First</h2><h6>Last</h6><p>Some <b>bold</b>, <i>italic</i>, <s>struck</s> and \
             <code>code</code>.</p><ul><li>one<ul><li>deep</li></ul></li><li>two</li></ul><ol><li>a</li></ol>\
             <blockquote>said</blockquote><pre>a  b\n  c</pre><hr><p>x<br>y</p>"
        ),
        "## Plan\n\n### First\n\n###### Last\n\nSome **bold**, *italic*, ~~struck~~ and `code`.\n\n\
         - one\n   - deep\n- two\n\n1. a\n\n> said\n\n```\na  b\n  c\n```\n\n---\n\nx  \ny"
    );
    assert_eq!(
        alone(
            "<b style=\"font-weight:normal\"><p><span style=\"font-weight:700\">bold</span> \
             <span style=\"font-style:italic\">italic</span> <span style=\"text-decoration:line-through\">struck</span> \
             normal</p></b>"
        ),
        "**bold** *italic* ~~struck~~ normal"
    );
}

#[test]
fn headings_stay_below_the_one_of_the_message() {
    let mail = html("<h1>One</h1><h5>Five</h5>");
    let options = CopyOptions { heading_shift: 2, ..options() };
    assert_eq!(mail.to_markdown(&[], &options), "### One\n\n###### Five");
}

#[test]
fn a_table_of_data_is_a_table_and_one_for_layout_is_text() {
    assert_eq!(
        alone(
            "<table border=\"1\"><tr><th>Piece</th><th>Weeks</th></tr><tr><td><h3>Linux</h3></td><td>8 | 9</td></tr>\
             </table>"
        ),
        "| Piece     | Weeks  |\n| --------- | ------ |\n| **Linux** | 8 \\| 9 |"
    );
    assert_eq!(
        alone("<table width=\"600\"><tr><td><p>Hello</p></td></tr><tr><td><p>World</p></td></tr></table>"),
        "Hello\n\nWorld"
    );
}

#[test]
fn what_the_sender_hid_is_left_out() {
    assert_eq!(
        alone(
            "<style>.pre{display:none}</style><div class=\"pre\">preheader</div><div style=\"display:none\">secret</div>\
             <span style=\"font-size:0\">tiny</span><p>Shown</p><script>x()</script>"
        ),
        "Shown"
    );
}

#[test]
fn links_lose_their_tracking_parameters_and_unsafe_ones_are_dropped() {
    assert_eq!(
        alone(
            "<p><a href=\"https://x.example/a?utm_source=n&amp;id=5&amp;fbclid=q\">the plan</a> \
             <a href=\"https://x.example/?utm_id=1\">https://x.example/?utm_id=1</a> https://x.example/b?gclid=1&amp;c=2 \
             <a href=\"mailto:a@fair.example\">a@fair.example</a> <a href=\"javascript:x()\">run</a> \
             <a href=\"file:///etc/passwd\">file</a> <a href=\"/rel\">rel</a></p>"
        ),
        "[the plan](https://x.example/a?id=5) <https://x.example/> https://x.example/b?c=2 <a@fair.example> run file rel"
    );
}

#[test]
fn images_are_only_their_names() {
    let markdown = alone(
        "<p>See <img src=\"cid:plan@x\" alt=\"x\"> <img src=\"https://cdn.example/i/road%20map.png?u=77\" alt=\"y\"> \
         <img src=\"https://cdn.example/open/77\" alt=\"The [logo]\"> <img src=\"cid:other@x\"> \
         <img src=\"data:image/png;base64,AAAA\" alt=\"dot\"> <img src=\"https://e.example/1f600.png\" alt=\"😀\"></p>\
         <a href=\"https://x.example/shop\"><img src=\"https://cdn.example/shop.jpg\"></a>",
    );
    assert_eq!(
        markdown,
        "See [Image: plan.png] [Image: road map.png] [Image: The [logo]] [Image] [Image: dot] 😀\n\n\
         [[Image: shop.jpg]](https://x.example/shop)"
    );
    assert!(!markdown.contains("cdn.example"));
}

#[test]
fn tracking_pixels_are_left_out() {
    assert_eq!(
        alone(
            "<p>Hi</p><img src=\"https://t.example/o.gif?u=1\" width=\"1\" height=\"1\">\
             <img src=\"https://t.example/p.gif\" style=\"display:none\">"
        ),
        "Hi"
    );
}

/// What is typed in a mail is not markup.
#[test]
fn text_that_looks_like_markdown_is_escaped() {
    for (body, wanted) in [
        ("*not bold*", "\\*not bold\\*"),
        ("# no heading", "\\# no heading"),
        ("- no list", "\\- no list"),
        ("1. no list", "1\\. no list"),
        ("[x](https://evil.example)", "\\[x\\](https://evil.example)"),
        ("![x](https://evil.example/a.png)", "!\\[x\\](https://evil.example/a.png)"),
        ("&lt;b&gt;x&lt;/b&gt;", "\\<b>x\\</b>"),
        ("R&amp;D for 5 * 3, snake_case [1]", "R&D for 5 * 3, snake_case [1]"),
        ("&amp;lt;", "\\&lt;"),
    ] {
        assert_eq!(alone(&format!("<div>{body}</div>")), wanted);
    }
}

/// Marks in two lines of a cell do not make a link or emphasis together.
#[test]
fn lines_of_a_cell_stay_apart() {
    let table = |cell: &str| {
        alone(&format!("<table border=\"1\"><tr><th>a</th><th>b</th></tr><tr><td>{cell}</td><td>c</td></tr></table>"))
    };
    assert!(table("one *<br>two").contains("| one *<br>two | c   |"));
    let link = table("[x](javascript:y<br>)");
    assert!(link.contains("| \\[x\\]\\(javascript\\:y<br>\\) |"), "{link}");
    let bold = table("[x](javascript:y<br><b>)</b>");
    assert!(!bold.contains("[x]("), "{bold}");
}

#[test]
fn an_empty_bullet_makes_no_heading() {
    assert_eq!(alone("<ul><li>a<ul><li></li><li>b</li></ul></li></ul>"), "* a\n   - b");
}

#[test]
fn addresses_in_brackets_stay_as_they_are() {
    assert_eq!(
        alone("<p><b>From:</b> Anna &lt;anna@fair.example&gt;; Tom &lt;tom@fair.example&gt; &lt;b&gt;</p>"),
        "**From:** Anna <anna@fair.example>; Tom <tom@fair.example> \\<b>"
    );
}

/// A list at the start of a mail is not part of the list of header lines.
#[test]
fn a_list_at_the_start_is_a_list_of_its_own() {
    for mail in
        [html("<ul><li>one</li><li>two</li></ul><p>x</p><ul><li>y</li></ul>"), plain("- one\n- two\n\nx\n\n- y")]
    {
        let markdown = mail.to_markdown(&[], &options());
        assert_eq!(markdown, "* one\n* two\n\nx\n\n- y");
        let lists = Parser::new_ext(&format!("- From: a\n\n{markdown}"), Options::empty())
            .filter(|event| matches!(event, Event::Start(Tag::List(_))))
            .count();
        assert_eq!(lists, 3);
    }
}

#[test]
fn a_table_keeps_its_caption() {
    assert_eq!(
        alone(
            "<table border=\"1\"><caption>Draft estimate, <b>pending</b> approval</caption><tr><th>Item</th><th>Cost</th>\
             </tr><tr><td>Paper</td><td>$900</td></tr></table>"
        ),
        "Draft estimate, **pending** approval\n\n| Item  | Cost |\n| ----- | ---- |\n| Paper | $900 |"
    );
}

#[test]
fn indentation_the_sender_kept_stays() {
    let code = "```\nif ready:\n    send()\nsave()\n```";
    assert_eq!(alone("<div style=\"white-space:pre-wrap\">if ready:\n    send()\nsave()</div>"), code);
    assert_eq!(alone("<pre>if ready:\n    send()\nsave()</pre>"), code);
    assert_eq!(
        alone("<div style=\"white-space:pre-wrap\">if <b>ready</b>:\n    send()\nsave()</div>"),
        "if **ready**:  \n\u{a0}\u{a0}\u{a0}\u{a0}send()  \nsave()"
    );
    assert_eq!(alone("<div style=\"white-space:pre-wrap\">one\ntwo  words</div>"), "one  \ntwo words");
    assert_eq!(alone("<div style=\"white-space:pre-line\">one\n    two</div>"), "one  \ntwo");
    let bold = "if ready:  \n\u{a0}\u{a0}\u{a0}\u{a0}**send()**  \nsave()";
    for call in [
        "    <b>send()</b>",
        "\t<b>send()</b>",
        "<b>    send()</b>",
        "  <b>  send()</b>",
        "<span>    </span><b>send()</b>",
    ] {
        let body = format!("<div style=\"white-space:pre-wrap\">if ready:\n{call}\nsave()</div>");
        assert_eq!(alone(&body), bold, "{call}");
    }
    for call in ["send()", "<b>send()</b>"] {
        let body = format!("<div style=\"white-space:pre-wrap\">if ready:\n {call}\nsave()</div>");
        let call = call.replace("<b>", "**").replace("</b>", "**");
        assert_eq!(alone(&body), format!("if ready:  \n\u{a0}{call}  \nsave()"));
    }
    assert_eq!(
        alone("<div style=\"white-space:pre-wrap\">one <b>two</b>\n    <div>three</div></div>"),
        "one **two**  \nthree"
    );
    assert_eq!(alone("<div>if ready:\n    send()\nsave()</div>"), "if ready: send() save()");
}

/// Text that was struck out stays so where the lines are indented too.
#[test]
fn indented_text_that_is_struck_stays_struck() {
    let struck = "~~Approved estimate:~~  \n\u{a0}\u{a0}\u{a0}\u{a0}~~$900~~";
    let text = "Approved estimate:\n    $900";
    for body in [
        format!("<div style=\"white-space:pre-wrap;text-decoration:line-through\">{text}</div>"),
        format!("<s><div style=\"white-space:pre-wrap\">{text}</div></s>"),
        format!("<div style=\"text-decoration:line-through\"><div style=\"white-space:pre-wrap\">{text}</div></div>"),
        format!("<pre><s>{text}</s></pre>"),
        format!("<pre style=\"text-decoration:line-through\">{text}</pre>"),
    ] {
        assert_eq!(alone(&body), struck, "{body}");
    }
}

/// Indented text in a cell does not make a table of data one for layout.
#[test]
fn a_table_with_indented_text_in_a_cell_stays_a_table() {
    let cell = "<div style=\"white-space:pre-wrap\">Subtotal\n    $900</div>";
    let markdown = alone(&format!(
        "<table><caption>Estimate</caption><tr><th>Item</th><th>Cost</th></tr><tr><td>Paper</td><td>{cell}</td></tr>\
         <tr><td>Ink</td><td>$15</td></tr></table>"
    ));
    assert!(markdown.starts_with("Estimate\n\n| Item"), "{markdown}");
    assert!(markdown.contains("Subtotal<br>\u{a0}\u{a0}\u{a0}\u{a0}$900 |"), "{markdown}");
    assert!(markdown.contains("| Ink"), "{markdown}");
}

/// The first message of the conversation below, and the answer to it.
const FIRST: &str =
    "<div dir=\"ltr\"><div>Hi Anna,</div><div><br></div><div>Shall we meet on Monday at ten? The room is \
                     free.</div><div><a href=\"https://x.example/room\">Room</a></div><div>Tomás</div></div>";

/// FIRST quoted the way each mail program does it, after an answer.
fn answers() -> Vec<(&'static str, String)> {
    let answer = "<div>Monday is fine.</div>";
    vec![
        (
            "Gmail",
            format!(
                "<div dir=\"ltr\">{answer}</div><br><div class=\"gmail_quote\"><div dir=\"ltr\" class=\"gmail_attr\">On Mon, \
                 23 Nov 2026 at 10:05, Tomás Ruiz &lt;<a href=\"mailto:t@fair.example\">t@fair.example</a>&gt; wrote:<br>\
                 </div><blockquote class=\"gmail_quote\" style=\"margin:0\">{FIRST}</blockquote></div>"
            ),
        ),
        (
            "Apple Mail",
            format!(
                "<body>{answer}<div><br><blockquote type=\"cite\"><div>On 23 Nov 2026, at 10:05, Tomás Ruiz \
                 &lt;t@fair.example&gt; wrote:</div><br><div>{FIRST}</div></blockquote></div></body>"
            ),
        ),
        (
            "Thunderbird",
            format!(
                "{answer}<div class=\"moz-cite-prefix\">On 23/11/2026 10:05, Tomás Ruiz wrote:<br></div>\
                 <blockquote type=\"cite\" cite=\"mid:1@x\">{FIRST}</blockquote>"
            ),
        ),
        (
            "Outlook",
            format!(
                "<div class=\"WordSection1\">{answer}<div><div style=\"border-top:solid 1pt\"><p><b>From:</b> Tomás Ruiz \
                 &lt;t@fair.example&gt;<br><b>Sent:</b> Monday, November 23, 2026 10:05<br><b>To:</b> Anna<br>\
                 <b>Subject:</b> Room</p></div></div>{FIRST}</div>"
            ),
        ),
    ]
}

#[test]
fn a_quote_the_conversation_has_is_left_out() {
    let first = html(FIRST);
    let first_as_text =
        plain("Hi Anna,\n\nShall we meet on Monday\nat ten? The room is free.\nRoom <https://x.example/room>\nTomás");
    for (program, body) in answers() {
        for others in [&first, &first_as_text] {
            assert_eq!(html(&body).to_markdown(&[others], &options()), "Monday is fine.", "{program}");
        }
    }
}

#[test]
fn a_quote_the_conversation_does_not_have_stays_a_quote() {
    let other = html("<p>Something else about Monday</p>");
    for (program, body) in answers() {
        let markdown = html(&body).to_markdown(&[&other], &options());
        assert!(markdown.starts_with("Monday is fine."), "{program}: {markdown}");
        assert!(markdown.contains("\n> Shall we meet on Monday at ten? The room is free."), "{program}: {markdown}");
        assert!(!markdown.contains("> >"), "{program}: {markdown}");
    }
    let gmail = html(&answers()[0].1).to_markdown(&[&other], &options());
    assert_eq!(
        gmail,
        "Monday is fine.\n\nOn Mon, 23 Nov 2026 at 10:05, Tomás Ruiz <t@fair.example> wrote:\n\n> Hi Anna,\n>\n\
         > Shall we meet on Monday at ten? The room is free.  \n> [Room](https://x.example/room)  \n> Tomás"
    );
}

/// What a quote says otherwise than the message is only there.
#[test]
fn a_changed_quote_stays() {
    let quoting = |quote: &str| {
        html(&format!(
            "<div>Please confirm.</div><div class=\"gmail_quote\"><div class=\"gmail_attr\">On 5 Nov 2026, Alex wrote:</div>\
             <blockquote class=\"gmail_quote\">{quote}</blockquote></div>"
        ))
    };
    let sent = "<div>8 seats are available. <a href=\"https://meet.example/old?utm_source=x\">Join the meeting</a> or \
                write to a@fair.example</div>";
    let copy = |quote: &str| quoting(quote).to_markdown(&[&html(sent)], &options());
    assert_eq!(copy(sent), "Please confirm.");
    assert_eq!(
        copy(&sent.replace("a@fair.example", "<a href=\"mailto:a@fair.example\">a@fair.example</a>")),
        "Please confirm."
    );
    assert!(copy(&sent.replace("8 seats", "10 seats")).contains("> 10 seats"));
    assert!(copy(&sent.replace("/old", "/new")).contains("(https://meet.example/new)"));
    assert!(copy(&sent.replace("8 seats", "<s>8 seats</s>")).contains("> ~~8 seats~~"));

    let rooms = "<div><a href=\"https://meet.example/old\">Monday room</a></div>\
                 <div><a href=\"https://meet.example/new\">Tuesday room</a></div>";
    let swapped = quoting("<div><a href=\"https://meet.example/new\">Monday room</a></div>");
    let markdown = swapped.to_markdown(&[&html(rooms)], &options());
    assert!(markdown.contains("> [Monday room](https://meet.example/new)"), "{markdown}");
    assert_eq!(quoting(rooms).to_markdown(&[&html(rooms)], &options()), "Please confirm.");

    for (quote, stays) in [
        ("> The limit is 10 seats.\n> 8 are taken", false),
        ("> The limit is >10 seats.", true),
        ("> The limit is 10 seats.\n> >8 are taken", true),
    ] {
        let text = plain(&format!("Please confirm.\n\nOn 5 Nov 2026, Alex wrote:\n{quote}"));
        let markdown = text.to_markdown(&[&plain("The limit is 10 seats.\n8 are taken")], &options());
        assert_eq!(markdown != "Please confirm.", stays, "{quote}: {markdown}");
    }

    let text = plain("Please confirm.\n\nOn 5 Nov, Alex wrote:\n> The room link is https://meet.example/new");
    let markdown = text.to_markdown(&[&plain("The room link is https://meet.example/old")], &options());
    assert!(markdown.ends_with("> The room link is https://meet.example/new"), "{markdown}");
}

/// The words between quoted lines are the mail; nothing of it is lost.
#[test]
fn a_quote_with_answers_between_its_lines_stays() {
    let first = html(FIRST);
    let inside = answers()[0].1.replace("The room is free.", "</div><div>Yes!</div><div>The room is free.");
    let markdown = html(&inside).to_markdown(&[&first], &options());
    assert!(markdown.contains("Yes!") && markdown.contains("> Shall we meet on Monday"), "{markdown}");

    let split =
        "<div>See below.</div><blockquote type=\"cite\"><div>Shall we meet on Monday at ten?</div></blockquote>\
                 <div>Yes</div><blockquote type=\"cite\"><div>The room is free.</div></blockquote>";
    assert_eq!(
        html(split).to_markdown(&[&first], &options()),
        "See below.\n\n> Shall we meet on Monday at ten?\n\nYes\n\n> The room is free."
    );
    let text = "> Shall we meet on Monday at ten?\nYes\n> The room is free.\n";
    assert_eq!(
        plain(text).to_markdown(&[&first], &options()),
        "> Shall we meet on Monday at ten?\n\nYes\n\n> The room is free."
    );
}

/// Each quoted message is looked for on its own, however deep it is.
#[test]
fn only_the_missing_one_of_several_quotes_stays() {
    let oldest = "<div>The offer is attached, as agreed on the phone.</div>";
    let second = format!(
        "<div>Hi Mira, looks good to me.</div><div class=\"gmail_quote\"><div class=\"gmail_attr\">On 1 Nov 2026 Mira \
         wrote:</div><blockquote class=\"gmail_quote\">{oldest}</blockquote></div>"
    );
    let third = format!(
        "<div>Signed.</div><div class=\"gmail_quote\"><div class=\"gmail_attr\">On 2 Nov 2026 Tomás wrote:</div>\
         <blockquote class=\"gmail_quote\">{second}</blockquote></div>"
    );
    let (oldest, second, third) = (html(oldest), html(&second), html(&third));
    assert_eq!(third.to_markdown(&[&oldest, &second], &options()), "Signed.");
    assert_eq!(
        third.to_markdown(&[&second], &options()),
        "Signed.\n\nOn 1 Nov 2026 Mira wrote:\n\n> The offer is attached, as agreed on the phone."
    );
    assert_eq!(
        third.to_markdown(&[&oldest], &options()),
        "Signed.\n\nOn 2 Nov 2026 Tomás wrote:\n\n> Hi Mira, looks good to me."
    );

    let text = plain(
        "Signed.\n\nOn 2 Nov 2026 Tomás wrote:\n> Hi Mira, looks good to me.\n>\n> On 1 Nov 2026 Mira wrote:\n\
         >> The offer is attached,\n>> as agreed on the phone.\n",
    );
    assert_eq!(text.to_markdown(&[&oldest, &second], &options()), "Signed.");
    assert_eq!(
        text.to_markdown(&[&second], &options()),
        "Signed.\n\nOn 1 Nov 2026 Mira wrote:\n\n> The offer is attached,\n> as agreed on the phone."
    );
    assert_eq!(
        text.to_markdown(&[&oldest], &options()),
        "Signed.\n\nOn 2 Nov 2026 Tomás wrote:\n\n> Hi Mira, looks good to me."
    );
    assert_eq!(
        text.to_markdown(&[], &options()),
        "Signed.\n\nOn 2 Nov 2026 Tomás wrote:\n\n> Hi Mira, looks good to me.\n>\n> On 1 Nov 2026 Mira wrote:\n>\n\
         > > The offer is attached,\n> > as agreed on the phone."
    );
}

/// Two messages that quote the same missing one both keep it.
#[test]
fn a_quote_in_another_message_is_not_that_message() {
    let quoting = |answer: &str| {
        html(&format!(
            "<div>{answer}</div><blockquote type=\"cite\"><div>On 1 Nov 2026, Mira wrote:</div><div>The offer is \
             attached.</div></blockquote>"
        ))
    };
    let (one, two) = (quoting("Fine."), quoting("Thanks."));
    assert!(one.to_markdown(&[&two], &options()).contains("> The offer is attached."));
}

#[test]
fn a_forwarded_message_is_a_quote_also_when_the_conversation_has_it() {
    let original = html(FIRST);
    let header = "---------- Forwarded message ---------<br>From: Tomás Ruiz<br>Date: Mon, 23 Nov 2026<br>Subject: \
                  Room<br>To: Anna<br><br>";
    let gmail = format!(
        "<div dir=\"ltr\">Please book it.<br><br><div class=\"gmail_quote\"><div class=\"gmail_attr\">{header}</div>\
         {FIRST}</div></div>"
    );
    let rimu = format!("<p>Please book it.</p><div>{header}</div><br>{FIRST}");
    for body in [&gmail, &rimu] {
        let markdown = html(body).to_markdown(&[&original], &options());
        assert_eq!(
            markdown,
            "Please book it.\n\n> ---------- Forwarded message ---------  \n> From: Tomás Ruiz  \n> Date: Mon, 23 Nov \
             2026  \n> Subject: Room  \n> To: Anna\n>\n> Hi Anna,\n>\n> Shall we meet on Monday at ten? The room is \
             free.  \n> [Room](https://x.example/room)  \n> Tomás"
        );
    }

    let outlook = CopiedText::from_html(&answers()[3].1, &trackers(), true);
    assert!(outlook.to_markdown(&[&original], &options()).contains("> Shall we meet on Monday at ten?"));
    let without_note = html(&gmail.replace("Please book it.<br><br>", ""));
    assert!(without_note.to_markdown(&[], &options()).starts_with("> ----------"));

    let text = plain(
        "Please book it.\n\n---------- Forwarded message ---------\nFrom: Tomás\nDate: Monday\nSubject: Room\n\nShall we \
         meet?\n",
    );
    assert_eq!(
        text.to_markdown(&[&original], &options()),
        "Please book it.\n\n> ---------- Forwarded message ---------\n> From: Tomás\n> Date: Monday\n> Subject: Room\n>\n\
         > Shall we meet?"
    );
}

/// Quotes are compared as they were written, then the rest is translated.
#[test]
fn a_translation_comes_after_the_quotes_are_settled() {
    let first = html(FIRST);
    let shout = |fragments: &[&str]| -> Vec<String> {
        fragments.iter().map(|fragment| fragment.replace("Monday is fine", "MONDAY IS FINE")).collect()
    };
    let options = CopyOptions { translate: Some(&shout), ..options() };
    assert_eq!(html(&answers()[0].1).to_markdown(&[&first], &options), "MONDAY IS FINE.");
    let text = plain("Monday is fine.\n\n> Shall we meet on Monday at ten?");
    assert_eq!(text.to_markdown(&[&first], &options), "MONDAY IS FINE.");
    assert_eq!(text.to_markdown(&[], &options), "MONDAY IS FINE.\n\n> Shall we meet on Monday at ten?");
}

#[test]
fn an_empty_mail_is_empty() {
    assert_eq!(alone(""), "");
    assert_eq!(alone("<div><br></div>"), "");
    assert_eq!(plain("\n\n").to_markdown(&[], &options()), "");
}
