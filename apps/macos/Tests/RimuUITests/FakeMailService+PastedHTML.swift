import Foundation
import RimuUI

/// Pasted HTML in the in-memory `MailService`: a stand-in for the core's
/// conversion that only tells HTML with a table from HTML without one.
extension FakeMailService {
    /// What the fake returns for any HTML that has a table.
    static let pastedTable: String = "| pasted |\n| ------ |\n"

    /// See `PastedHTMLService.pastedTablesMarkdown(html:)`.
    ///
    /// - Parameter html: The pasted HTML.
    /// - Returns: `pastedTable` when the HTML has a `<table` tag, else `nil`.
    func pastedTablesMarkdown(html: String) -> String? {
        html.range(of: "<table", options: .caseInsensitive) == nil ? nil : Self.pastedTable
    }
}
