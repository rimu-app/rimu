import Foundation

/// The core's reading of HTML pasted into a Markdown draft.
public protocol PastedHTMLService: AnyObject, Sendable {
    /// Markdown for pasted HTML that holds a table: every data table as a
    /// pipe table (merged cells flattened, a line break inside a cell
    /// written as `<br>`) and the text around them as plain text. Pure
    /// computation on the given string; nothing is read from the store.
    ///
    /// - Parameter html: The HTML a pasteboard offers. It is not trusted.
    /// - Returns: The Markdown, ending with a line feed, or `nil` when the
    ///   HTML has no data table and the plain text should be pasted.
    func pastedTablesMarkdown(html: String) -> String?
}
