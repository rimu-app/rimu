import Foundation
import RimuCore

/// Pasted HTML, forwarded to the core.
extension RimuMailService {
    /// Forwards to `Rimu.pastedTablesMarkdown(html:)`.
    ///
    /// - Parameter html: The HTML a pasteboard offers.
    /// - Returns: The Markdown, or `nil` when the HTML has no data table.
    public func pastedTablesMarkdown(html: String) -> String? {
        // Reads only the given string, nothing from the store.
        core.pastedTablesMarkdown(html: html)
    }
}
