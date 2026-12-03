import PDFKit
import WebKit

/// Measures how tall a loaded document is, without running any JavaScript.
///
/// WebKit's PDF export of the whole page (`pdf(configuration:)` with no rect)
/// lays the document out at the web view's current width and returns one
/// page as tall as the content; that page's height is the content height.
@MainActor
public enum ContentHeight {
    /// The document's height at the web view's current width.
    ///
    /// - Parameter webView: A web view that finished loading.
    /// - Returns: The height in points, or `nil` when the export failed.
    public static func measure(_ webView: WKWebView) async -> CGFloat? {
        guard let data = try? await webView.pdf(configuration: WKPDFConfiguration()),
            let document = PDFDocument(data: data)
        else {
            return nil
        }
        var height: CGFloat = 0
        for index in 0..<document.pageCount {
            height += document.page(at: index)?.bounds(for: .mediaBox).height ?? 0
        }
        return height > 0 ? height.rounded(.up) : nil
    }
}
