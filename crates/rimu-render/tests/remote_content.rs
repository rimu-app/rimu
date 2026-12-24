//! Remote-content detection and cid rewriting.

mod common;
use common::{allow, block};

#[test]
fn detects_remote_references() {
    let cases = [
        "<img src=\"https://t.example/p.gif\">",
        "<img src=\"http://t.example/p.gif\">",
        "<img src=\"//t.example/p.gif\">",
        "<img srcset=\"a.png 1x, https://t.example/b.png 2x\" src=\"cid:a\">",
        "<table background=\"https://t.example/bg.png\"><tr><td>x</td></tr></table>",
        "<table><tr><td background=\"http://t.example/bg.png\">x</td></tr></table>",
        "<div style=\"background:url(https://t.example/b.png)\">x</div>",
        "<div style=\"background: URL( 'http://t.example/b.png' )\">x</div>",
        "<style>p{background:url(\"https://t.example/b.png\")}</style><p>x</p>",
        "<style>@import url(https://t.example/a.css);</style><p>x</p>",
        "<style>@import 'https://t.example/a.css';</style><p>x</p>",
    ];
    for html in cases {
        assert!(block(html).has_remote_content, "block: {html}");
        assert!(allow(html).has_remote_content, "allow: {html}");
    }
}

#[test]
fn no_false_positives() {
    let cases = [
        "<img src=\"data:image/png;base64,AAAA\">",
        "<img src=\"cid:logo@mail\">",
        "<a href=\"https://example.com/\">link</a><p>see https://example.com</p>",
        "<div style=\"color:red;background:url(data:image/png;base64,AAAA)\">x</div>",
        "<style>p{color:red}</style><p>x</p>",
    ];
    for html in cases {
        assert!(!block(html).has_remote_content, "{html}");
    }
}

#[test]
fn only_mail_that_surely_loads_nothing_is_self_contained() {
    for html in [
        "<p style=\"color:red\">x</p><a href=\"https://example.com/\">link</a>",
        "<img src=\"cid:logo@mail\"><style>p{color:red}</style>",
    ] {
        assert!(block(html).is_self_contained, "{html}");
    }
    for html in [
        "<img src=\"https://t.example/p.gif\">",
        // Not reported as remote, and still able to load.
        "<p style=\"background:\\75 rl(ht\\74 p://t.example/b.png)\">x</p>",
        "<style>p{background:\\75 rl(ht\\74 p://t.example/b.png)}</style><p>x</p>",
        "<p style='background:image-set(\"//t.example/b.png\" 1x)'>x</p>",
    ] {
        assert!(!block(html).is_self_contained, "{html}");
    }
}

#[test]
fn cid_sources_are_rewritten() {
    let doc = block("<img src=\"cid:logo@mail.example\" alt=\"l\">").document;
    assert!(doc.contains("src=\"rimu-cid:logo%40mail.example\""), "{doc}");
    assert!(!doc.contains("src=\"cid:"));
    let spaced = block("<img src=\"CID:a b\">").document;
    assert!(spaced.contains("rimu-cid:a%20b"));
}

#[test]
fn cid_links_are_dropped() {
    let doc = block("<a href=\"cid:x\">x</a>").document;
    assert!(!doc.contains("cid:x"));
}

#[test]
fn remote_images_stay_in_markup_only_when_allowed() {
    // Blocked images are replaced by a placeholder; the CSP blocks whatever else is remote.
    let html = "<img src=\"https://t.example/p.gif\">";
    assert!(!block(html).document.contains("https://t.example/p.gif"));
    assert!(block(html).document.contains("p.gif · blocked from t.example"));
    assert!(allow(html).document.contains("https://t.example/p.gif"));
}

#[test]
fn csp_differs_by_policy() {
    let b = block("<p>x</p>").document;
    let a = allow("<p>x</p>").document;
    assert!(b.contains("content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data: rimu-cid:\""));
    assert!(
        a.contains("content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data: rimu-cid: https: http:\"")
    );
    for doc in [&a, &b] {
        assert!(doc.starts_with("<!DOCTYPE html>"));
        assert!(doc.contains("<meta charset=\"utf-8\">"));
        assert!(doc.contains("<style id=\"rimu-base\">"));
        assert!(doc.find("Content-Security-Policy").unwrap() < doc.find("<body").unwrap());
    }
}

#[test]
fn counts_images_and_removes_trackers() {
    let html = "<p>Hi</p>\
        <img src=\"https://cdn.example/a.png\" width=\"600\">\
        <img src=\"https://cdn.example/b.png\">\
        <img src=\"https://t.example/open?id=1&amp;u=2\" width=\"1\" height=\"1\">\
        <img src=\"http://t.example/p.gif\" style=\"display:none\">\
        <img src=\"https://t.example/q.gif\" height=\"0\" alt=\"a > b\">\
        <img src=\"cid:logo\" width=\"1\">";
    for rendered in [block(html), allow(html)] {
        assert_eq!((rendered.remote_images, rendered.trackers), (2, 3), "{}", rendered.document);
        assert!(rendered.has_remote_content);
        assert!(!rendered.document.contains("t.example"), "trackers are gone: {}", rendered.document);
        assert!(rendered.document.contains("rimu-cid:logo"), "inline images stay");
    }
    let allowed = allow(html).document;
    assert!(allowed.contains("cdn.example/a.png") && allowed.contains("cdn.example/b.png"));
    assert!(!common::body_lower(&allowed).contains("rimu-blocked"));
}

#[test]
fn blocked_images_become_placeholders() {
    let html = "<p>Chart:</p>\
        <img src=\"https://cdn.ruiz.dev/img/roadmap-q1.png?v=2\" width=\"520\" height=\"180\">\
        <img src=\"https://cdn.ruiz.dev/\" alt=\"A <b> chart\">\
        <img src=\"https://cdn.ruiz.dev/x/\" width=\"100%\">";
    let body = common::body_lower(&block(html).document);
    assert!(!body.contains("<img"), "no remote image is left: {body}");
    assert!(body.contains("<div class=\"rimu-blocked\" style=\"width:520px;height:180px\"><div><svg"));
    assert!(body.contains("<span>roadmap-q1.png · blocked from cdn.ruiz.dev</span>"), "{body}");
    assert!(body.contains("<span>a &lt;b&gt; chart · blocked from cdn.ruiz.dev</span>"), "{body}");
    assert!(
        body.contains("<div class=\"rimu-blocked\" style=\"min-width:48px\"><div><svg"),
        "no size without both dimensions: {body}"
    );
    assert!(body.contains("<span>image · blocked from cdn.ruiz.dev</span>"), "{body}");
}

#[test]
fn small_blocked_images_drop_the_caption_then_the_icon() {
    let logo =
        common::body_lower(&block("<img src=\"https://x.example/logo.png\" width=\"74\" height=\"24\">").document);
    assert!(logo.contains("style=\"width:74px;height:24px\"><div><svg") && !logo.contains("blocked from"), "{logo}");
    let dot = common::body_lower(&block("<img src=\"https://x.example/a.png\" width=\"20\" height=\"20\">").document);
    assert!(dot.contains("<div class=\"rimu-blocked\" style=\"width:20px;height:20px\"><div></div></div>"), "{dot}");
}

#[test]
fn a_message_with_only_trackers_has_nothing_to_load() {
    let rendered = block("<p>Hi</p><img src=\"https://t.example/p.gif\" width=\"1\" height=\"1\">");
    assert_eq!((rendered.remote_images, rendered.trackers), (0, 1));
    assert!(!rendered.has_remote_content);
}

#[test]
fn remote_css_counts_as_content_but_not_as_an_image() {
    let rendered = block("<div style=\"background:url(https://cdn.example/bg.png)\">x</div>");
    assert_eq!((rendered.remote_images, rendered.trackers), (0, 0));
    assert!(rendered.has_remote_content);
}

#[test]
fn known_trackers_are_removed_under_both_policies_and_named() {
    // Mailchimp (also a 1 px pixel: counted once), SendGrid in CSS, beehiiv in
    // a `background` attribute, Mailchimp again, then an ordinary image.
    let html = "<p>Hi</p>\
        <img src=\"https://us5.list-manage.com/track/open.php?u=1&amp;id=2\" width=\"1\" height=\"1\">\
        <div style=\"background:url(&quot;https://u1.ct.sendgrid.net/wf/open?upn=x&quot;)\">a</div>\
        <table background=\"https://link.mail.beehiiv.com/ss/o/abc\"><tr><td>b</td></tr></table>\
        <img src=\"https://mandrillapp.com/track/open.php?u=3\" width=\"600\" height=\"200\">\
        <style>p{background:url(https://substack.com/o/xyz)}</style>\
        <img src=\"https://cdn.example/hero.png\" width=\"600\" height=\"200\">";
    for rendered in [block(html), allow(html)] {
        let body = common::body_lower(&rendered.document);
        assert_eq!((rendered.remote_images, rendered.trackers), (1, 5), "{body}");
        assert_eq!(rendered.tracker_names, ["Mailchimp", "SendGrid", "beehiiv", "Substack"]);
        let blocked: Vec<(Option<&str>, &str)> =
            rendered.blocked_trackers.iter().map(|b| (b.vendor.as_deref(), b.host.as_str())).collect();
        assert_eq!(
            blocked,
            [
                (Some("Mailchimp"), "us5.list-manage.com"),
                (Some("SendGrid"), "u1.ct.sendgrid.net"),
                (Some("beehiiv"), "link.mail.beehiiv.com"),
                (Some("Mailchimp"), "mandrillapp.com"),
                (Some("Substack"), "substack.com"),
            ]
        );
        for host in ["list-manage", "sendgrid", "beehiiv", "mandrillapp", "substack.com"] {
            assert!(!body.contains(host), "{host} is gone: {body}");
        }
        assert!(body.contains("data:,"), "CSS tracker URLs are made inert: {body}");
        assert!(rendered.has_remote_content, "the hero image is still remote content");
    }
    assert!(allow(html).document.contains("https://cdn.example/hero.png"));
}

#[test]
fn a_message_with_only_known_trackers_has_nothing_to_load() {
    let rendered = allow(
        "<p>Hi</p><img src=\"https://t.yesware.com/t/abc/open.png\" width=\"300\" height=\"50\">\
         <table><tr><td background=\"https://pixel.watch/x\">x</td></tr></table>",
    );
    assert_eq!((rendered.remote_images, rendered.trackers), (0, 2), "{}", rendered.document);
    assert_eq!(rendered.tracker_names, ["Yesware", "pixel.watch"]);
    assert!(!rendered.has_remote_content);
}

#[test]
fn pixel_trackers_have_no_name() {
    let rendered = block(
        "<img src=\"https://T.example/p.gif\" width=\"1\" height=\"1\">\
         <img src=\"https://t.example/q.gif\" style=\"display:none\">\
         <img src=\"https://u.example/r.gif\" height=\"0\">\
         <img src=\"https://us5.list-manage.com/track/open.php?u=1\" width=\"1\">",
    );
    assert_eq!(rendered.trackers, 4, "every removed image counts");
    assert_eq!(rendered.tracker_names, ["Mailchimp"]);
    let blocked: Vec<(Option<&str>, &str)> =
        rendered.blocked_trackers.iter().map(|b| (b.vendor.as_deref(), b.host.as_str())).collect();
    assert_eq!(blocked, [(None, "t.example"), (None, "u.example"), (Some("Mailchimp"), "us5.list-manage.com")]);
}

/// Allowing remote content does not change how a mail is shown in a dark
/// app: a mail whose dark rule only swaps the logo and recolours links stays
/// light-only (so the app darkens it and offers "Show Original") whether its
/// remote images load or not.
#[test]
fn allowing_remote_content_keeps_the_colour_verdict() {
    let html = "<style>.body{color:#333}@media (prefers-color-scheme: dark) { .dark-img { display:block !important } \
                .light-img { display:none !important } .link { color:#ffffff !important } }</style>\
                <table bgcolor=\"#FFFFFF\"><tr><td class=\"body\"><img class=\"light-img\" src=\"https://img.example/logo.png\">\
                <img src=\"https://t.example/open.gif\" width=\"1\" height=\"1\">Dear customer</td></tr></table>";
    assert_eq!(block(html).color_support, rimu_render::ColorSupport::LightOnly);
    assert_eq!(allow(html).color_support, rimu_render::ColorSupport::LightOnly);
}
