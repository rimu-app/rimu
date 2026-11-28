import Foundation
import ShideCore
import WebKit

/// Serves `shide-cid:` inline images to the message web view.
///
/// Each request is answered with the core's `inlineImage(messageId:contentId:)`
/// for the message currently shown. Only `image/*` parts are served.
@MainActor
public final class CIDSchemeHandler: NSObject, WKURLSchemeHandler {
    /// Loads an inline image: (message id, content id) to image or `nil`; runs off the main thread.
    public typealias Loader = @Sendable (UInt64, String) async throws -> InlineImage?

    /// The message whose images are served; set before each document load.
    public var messageID: UInt64?

    /// The image loader.
    private let loader: Loader
    /// Tasks started and not yet stopped; WebKit forbids answering a stopped task.
    private var activeTasks: Set<ObjectIdentifier> = []

    /// Create a handler.
    ///
    /// - Parameter loader: The image loader.
    public init(loader: @escaping Loader) {
        self.loader = loader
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
        guard let messageID else {
            // A compose preview has no message, so it has no inline images.
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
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
