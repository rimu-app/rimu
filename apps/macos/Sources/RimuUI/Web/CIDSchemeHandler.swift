import Foundation
import RimuCore
import WebKit

/// Serves `rimu-cid:` inline images to the message web view.
///
/// Each request goes to the loader with the message currently shown (the
/// reader asks the core's `inlineImage(messageId:contentId:)`) or, for a
/// compose preview, with no message (the draft serves its own inline images).
/// Only `image/*` parts are served.
@MainActor
public final class CIDSchemeHandler: NSObject, WKURLSchemeHandler {
    /// Loads an inline image: (message id or `nil` for a draft, content id) to image or `nil`.
    public typealias Loader = @Sendable (UInt64?, String) async throws -> InlineImage?

    /// The message whose images are served; set before each document load.
    public var messageID: UInt64?

    /// The image loader; set again when the web view is handed to another
    /// message (`MessageWebViewPool`). A request already being answered
    /// keeps the loader and the message it started with.
    public var loader: Loader
    /// Tasks started and not yet stopped; WebKit forbids answering a stopped task.
    private var activeTasks: Set<ObjectIdentifier> = []

    /// Create a handler.
    ///
    /// - Parameter loader: The image loader.
    public init(loader: @escaping Loader) {
        self.loader = loader
    }

    /// Load the inline image a `rimu-cid:` URL names, for the message now
    /// shown (the same bytes the web view gets).
    ///
    /// - Parameter url: A `rimu-cid:` URL from the document.
    /// - Returns: The image, or `nil` for another URL, a missing image or
    ///   a part that is not `image/*`.
    public func image(for url: URL) async -> InlineImage? {
        guard let contentID = CIDURL.contentID(from: url) else { return nil }
        guard let image = try? await loader(messageID, contentID), image.mime.lowercased().hasPrefix("image/") else {
            return nil
        }
        return image
    }

    /// Start answering a request (called by WebKit).
    ///
    /// - Parameters:
    ///   - webView: The requesting web view.
    ///   - urlSchemeTask: The request to answer.
    public func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, let contentID = CIDURL.contentID(from: url) else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let messageID: UInt64? = self.messageID
        let key: ObjectIdentifier = ObjectIdentifier(urlSchemeTask)
        activeTasks.insert(key)
        let loader: Loader = self.loader
        Task { @MainActor [weak self] in
            let image: InlineImage? = try? await loader(messageID, contentID)
            guard let self, self.activeTasks.remove(key) != nil else {
                return
            }
            guard let image, image.mime.lowercased().hasPrefix("image/") else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            let response: URLResponse = URLResponse(
                url: url,
                mimeType: image.mime,
                expectedContentLength: image.data.count,
                textEncodingName: nil
            )
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(image.data)
            urlSchemeTask.didFinish()
        }
    }

    /// Stop answering a request (called by WebKit when the load is cancelled).
    ///
    /// - Parameters:
    ///   - webView: The requesting web view.
    ///   - urlSchemeTask: The request that was stopped.
    public func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        activeTasks.remove(ObjectIdentifier(urlSchemeTask))
    }
}
