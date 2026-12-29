//! The list items of a draft that its next line can belong to.

/// A list item that the next line of a Markdown text can belong to.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OpenListItem {
    /// Where its marker starts, in UTF-16 units.
    pub start: u32,
    /// The column its text starts at: how far a line is indented to be in it.
    pub text_column: u32,
}

/// Find the list items that are open at the end of a text.
///
/// Input: Markdown whose last line is complete. Returns the items that a
/// line after it is in when it is indented far enough, the outermost first,
/// as the outgoing mail has them.
#[uniffi::export]
pub fn open_list_items(markdown: String) -> Vec<OpenListItem> {
    let number = |n: usize| u32::try_from(n).unwrap_or(u32::MAX);
    rimu_render::open_list_items(&markdown)
        .into_iter()
        .map(|item| OpenListItem { start: number(item.start), text_column: number(item.text_column) })
        .collect()
}
