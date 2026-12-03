import Foundation

/// The `kitte-cid:` URL scheme the core uses for inline images.
///
/// The core writes `kitte-cid:<percent-encoded content id>`; the app decodes
/// exactly once.
public enum CIDURL {
    /// The scheme name.
    public static let scheme: String = "kitte-cid"

    /// Extract the content id from a `kitte-cid:` URL.
    ///
    /// - Parameter url: The requested URL.
    /// - Returns: The decoded content id, or `nil` for another scheme, an empty
    ///   id or malformed percent-encoding.
    public static func contentID(from url: URL) -> String? {
        guard url.scheme?.lowercased() == scheme else {
            return nil
        }
        let text: String = url.absoluteString
        guard let colon = text.firstIndex(of: ":") else {
            return nil
        }
        let encoded: Substring = text[text.index(after: colon)...]
        guard !encoded.isEmpty, let decoded = encoded.removingPercentEncoding, !decoded.isEmpty else {
            return nil
        }
        return decoded
    }
}
