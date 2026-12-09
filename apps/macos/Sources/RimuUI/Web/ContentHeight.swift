import PDFKit
import WebKit

/// Measures how tall and how wide a loaded document is, without running any
/// JavaScript.
///
/// WebKit's PDF export of the whole page (`pdf(configuration:)` with no rect)
/// lays the document out at the web view's current width and returns one
/// page as tall and as wide as the content; that page's height is the
/// content height and its width the content width.
@MainActor
public enum ContentHeight {
    /// The document's height at the web view's current width and page zoom.
    ///
    /// - Parameter webView: A web view that finished loading.
    /// - Returns: The height in points, or `nil` when the export failed.
    public static func measure(_ webView: WKWebView) async -> CGFloat? {
        await size(webView)?.height
    }

    /// The document's size at the web view's current width and page zoom.
    ///
    /// The exported page is as wide as the content: the view's width, or more
    /// when the document overflows sideways (a table with a fixed width).
    /// Both sides are in the view's points, so a page zoom is already applied.
    ///
    /// - Parameter webView: A web view that finished loading.
    /// - Returns: The content's width and height in points (never less than
    ///   the view's own), or `nil` when the export failed.
    public static func size(_ webView: WKWebView) async -> CGSize? {
        guard let data = try? await webView.pdf(configuration: WKPDFConfiguration()),
            let document = PDFDocument(data: data)
        else {
            return nil
        }
        var width: CGFloat = 0
        var height: CGFloat = 0
        for index in 0..<document.pageCount {
            let bounds: CGRect = document.page(at: index)?.bounds(for: .mediaBox) ?? .zero
            width = max(width, bounds.width)
            height += bounds.height
        }
        return height > 0 ? CGSize(width: width.rounded(.up), height: height.rounded(.up)) : nil
    }
}
