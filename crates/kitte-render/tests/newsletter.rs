//! Table-layout newsletter HTML keeps its structure.

mod common;
use common::block;

const NEWSLETTER: &str = r##"<html><head><title>x</title>
<meta http-equiv="refresh" content="5"><style>.btn{color:#fff;background:#06c}@media (max-width:600px){.col{width:100%}}</style></head>
<body bgcolor="#eeeeee" style="margin:0">
<center>
<table width="600" border="0" cellpadding="0" cellspacing="0" align="center" bgcolor="#ffffff" class="wrap" id="outer" dir="ltr" lang="en">
<tr><td valign="top" align="center" height="40" colspan="2" style="padding:10px"><font face="Arial" color="#333" size="2">Hello</font></td></tr>
<tr><td><h1>Title</h1><ul><li>one</li><li>two</li></ul>
<img src="cid:hero" width="580" height="200" alt="hero">
<a class="btn" href="https://example.com/x?a=1&b=2">Go</a></td></tr>
</table></center></body></html>"##;

#[test]
fn table_structure_and_attributes_survive() {
    let doc = block(NEWSLETTER).document;
    for needle in [
        "<center>",
        "<table",
        "width=\"600\"",
        "border=\"0\"",
        "cellpadding=\"0\"",
        "cellspacing=\"0\"",
        "align=\"center\"",
        "bgcolor=\"#ffffff\"",
        "class=\"wrap\"",
        "id=\"outer\"",
        "dir=\"ltr\"",
        "lang=\"en\"",
        "valign=\"top\"",
        "height=\"40\"",
        "colspan=\"2\"",
        "style=\"padding:10px\"",
        "<font",
        "face=\"Arial\"",
        "color=\"#333\"",
        "<h1>Title</h1>",
        "<ul><li>one</li><li>two</li></ul>",
        "kitte-cid:hero",
        ".btn{color:#fff;background:#06c}",
        "@media (max-width:600px)",
        "<td",
        "<tr>",
    ] {
        assert!(doc.contains(needle), "missing {needle:?} in {doc}");
    }
    assert!(!doc.contains("http-equiv=\"refresh\""));
    assert!(!doc.contains("<title>"));
}

#[test]
fn style_block_text_is_not_escaped() {
    let doc = block("<style>a > b { color: red }</style><p>x</p>").document;
    assert!(doc.contains("a > b { color: red }"), "{doc}");
}
