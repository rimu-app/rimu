//! Pasting HTML into a Markdown draft across the bridge: a pure call the
//! editor makes when the pasteboard offers HTML (see
//! `rimu_render::pasted_tables_markdown`).

use crate::Rimu;

#[uniffi::export]
impl Rimu {
    /// Markdown for pasted HTML that holds a table.
    ///
    /// Input: the HTML a pasteboard offers, from a mail, a web page or a
    /// spreadsheet; it is not trusted and only its structure and text are
    /// read. Every data table becomes a pipe table (merged cells flattened,
    /// a line break inside a cell written as `<br>`) and the text around
    /// them plain text. Nothing is read from the store. Returns the
    /// Markdown, ending with a line feed, or `None` when the HTML has no
    /// data table, so the editor pastes the plain text as before.
    pub fn pasted_tables_markdown(&self, html: String) -> Option<String> {
        rimu_render::pasted_tables_markdown(&html)
    }
}

#[cfg(test)]
mod tests {
    use crate::Rimu;

    /// The conversion crosses the bridge: a table comes back as a pipe
    /// table, HTML without one as nothing.
    #[test]
    fn pasted_tables_cross_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let table = "<table><tr><td>a</td><td>b</td></tr><tr><td>1</td><td>2</td></tr></table>";
        assert_eq!(
            rimu.pasted_tables_markdown(table.into()).as_deref(),
            Some("| a   | b   |\n| --- | --- |\n| 1   | 2   |\n")
        );
        assert_eq!(rimu.pasted_tables_markdown("<p>no table</p>".into()), None);
    }
}
