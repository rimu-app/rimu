import Foundation

/// Pasting HTML into the draft's Markdown.
extension ComposeModel {
    /// Markdown for pasted HTML that holds a table, from the core
    /// (`PastedHTMLService`). It runs where it is called: the core only
    /// reads the given string, and the editor caps its size.
    ///
    /// - Parameter html: The HTML a pasteboard offers.
    /// - Returns: The Markdown to insert, or `nil` when the HTML has no
    ///   table and the plain text should be pasted.
    func pastedTablesMarkdown(html: String) -> String? {
        mailService.pastedTablesMarkdown(html: html)
    }
}
