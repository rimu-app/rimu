import AppKit
import Foundation
import RimuCore
import UniformTypeIdentifiers

/// An image of a message, ready to be written to a file.
public struct MessageImageFile: Equatable, Sendable {
    /// The bytes.
    public let data: Data
    /// The MIME type, lower-cased, always `image/…`.
    public let mime: String
    /// A file name with an extension that fits the type.
    public let filename: String
}

/// Why an image of a message could not be opened or saved.
public enum MessageImageError: Error, Equatable {
    /// The address is not one a message image can have.
    case unsupportedAddress
    /// The message has no such inline image.
    case notFound
    /// What came back is not an image, or the server refused.
    case notAnImage
    /// The image is larger than `MessageImageActions.maxBytes`.
    case tooLarge
    /// The type could run code when opened (an SVG opens in a browser).
    case unsafeToOpen
}

/// Opens or saves an image of a message for the image context menu.
///
/// The bytes come from where the web view got them: an inline image
/// (`rimu-cid:`) from the message through the loader, a `data:` image from
/// its own address, and a remote image over the network with no cookies and
/// no cache. A remote image is only in the document, and so only in the
/// menu, when remote content is allowed for the message.
///
/// The file name's extension always comes from the image type, never from
/// the message, so nothing that is not an image type lands on disk under a
/// runnable name. Files are marked as downloaded (quarantined).
@MainActor
public final class MessageImageActions {
    /// Fetches the bytes at an address: `data:`, `http:` or `https:`.
    public typealias Fetch = @Sendable (URL) async throws -> (Data, URLResponse)

    /// The largest image opened or saved, in bytes.
    public static let maxBytes: Int = 64 * 1024 * 1024

    /// The actions the app uses.
    public static let live: MessageImageActions = MessageImageActions()

    /// Where "Open" writes its file.
    private let session: AttachmentSession
    /// Where "Download" writes its file; `nil` asks the system for Downloads.
    private let downloads: URL?
    /// Fetches `data:` and remote images.
    private let fetch: Fetch
    /// Opens a file with its default app.
    private let openFile: @MainActor (URL) -> Void
    /// Tells the system a download finished.
    private let downloaded: @MainActor (URL) -> Void
    /// Signals that the action failed.
    private let failed: @MainActor (Error) -> Void

    /// Create the actions.
    ///
    /// - Parameters:
    ///   - session: Where "Open" writes its file.
    ///   - downloads: Where "Download" writes; `nil` is the user's Downloads folder.
    ///   - fetch: Fetches `data:` and remote images; defaults to `ephemeralFetch`.
    ///   - openFile: Opens a file; defaults to `NSWorkspace.shared.open`.
    ///   - downloaded: Called with the saved file; by default the Dock's
    ///     Downloads stack bounces, as it does for a browser download.
    ///   - failed: Called when an action fails; by default the system alert sound plays.
    public init(
        session: AttachmentSession = .shared,
        downloads: URL? = nil,
        fetch: @escaping Fetch = MessageImageActions.ephemeralFetch,
        openFile: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
        downloaded: @escaping @MainActor (URL) -> Void = { file in
            DistributedNotificationCenter.default().post(
                name: Notification.Name("com.apple.DownloadFileFinished"), object: file.path)
        },
        failed: @escaping @MainActor (Error) -> Void = { _ in NSSound.beep() }
    ) {
        self.session = session
        self.downloads = downloads
        self.fetch = fetch
        self.openFile = openFile
        self.downloaded = downloaded
        self.failed = failed
    }

    /// Fetch an address without cookies, cache or stored credentials, at
    /// most `maxBytes` (see `boundedFetch(maxBytes:configuration:)`).
    ///
    /// - Parameter url: The address.
    /// - Returns: The bytes and the response.
    /// - Throws: The network error, or `MessageImageError.tooLarge`.
    public static let ephemeralFetch: Fetch = boundedFetch(maxBytes: maxBytes)

    /// A session configuration with no cookies, cache or stored credentials,
    /// 30 seconds without data and two minutes in all.
    ///
    /// - Returns: A new configuration.
    nonisolated static func ephemeralConfiguration() -> URLSessionConfiguration {
        let configuration: URLSessionConfiguration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        return configuration
    }

    /// A fetch that refuses a body over a limit: at once when the declared
    /// length is over it, else as soon as the streamed bytes pass it, without
    /// reading the rest.
    ///
    /// - Parameters:
    ///   - maxBytes: The most bytes accepted.
    ///   - configuration: Makes each fetch's session configuration.
    /// - Returns: The fetch; it throws the network error or `MessageImageError.tooLarge`.
    nonisolated static func boundedFetch(
        maxBytes: Int,
        configuration: @escaping @Sendable () -> URLSessionConfiguration = { MessageImageActions.ephemeralConfiguration() }
    ) -> Fetch {
        { url in
            let session: URLSession = URLSession(configuration: configuration())
            defer { session.invalidateAndCancel() }
            let (bytes, response): (URLSession.AsyncBytes, URLResponse) = try await session.bytes(from: url)
            let data: Data = try await collect(bytes, expectedLength: response.expectedContentLength, limit: maxBytes)
            return (data, response)
        }
    }

    /// Read a byte stream into memory, stopping as soon as it passes a limit.
    ///
    /// - Parameters:
    ///   - bytes: The stream.
    ///   - expectedLength: The declared length, or a negative number when unknown.
    ///   - limit: The most bytes accepted.
    /// - Returns: The bytes.
    /// - Throws: `MessageImageError.tooLarge` when the declared length or the
    ///   bytes read pass the limit (at most `limit + 1` bytes are read), or the stream's error.
    nonisolated static func collect<Bytes: AsyncSequence>(
        _ bytes: Bytes, expectedLength: Int64, limit: Int
    ) async throws -> Data where Bytes.Element == UInt8 {
        guard expectedLength <= Int64(limit) else {
            throw MessageImageError.tooLarge
        }
        var data: Data = Data()
        if expectedLength > 0 {
            data.reserveCapacity(Int(expectedLength))
        }
        for try await byte in bytes {
            guard data.count < limit else {
                throw MessageImageError.tooLarge
            }
            data.append(byte)
        }
        return data
    }

    /// Carry out an image menu item.
    ///
    /// - Parameters:
    ///   - intent: Open or download.
    ///   - url: The image's address from the web view.
    ///   - messageID: The message shown (for inline images); `nil` for a draft.
    ///   - loader: Loads inline images.
    /// - Returns: The written file, or `nil` when it failed (`failed` was called).
    @discardableResult
    public func perform(
        _ intent: ImageMenuIntent, url: URL, messageID: UInt64?, loader: @escaping CIDSchemeHandler.Loader
    ) async -> URL? {
        do {
            let image: MessageImageFile = try await load(url: url, messageID: messageID, loader: loader)
            switch intent {
            case .open:
                guard !RiskyFileTypes.isRisky(filename: image.filename, mime: image.mime) else {
                    throw MessageImageError.unsafeToOpen
                }
                let session: AttachmentSession = self.session
                let file: URL = try await Background.run { () throws -> URL in
                    let file: URL = try session.write(image.data, filename: image.filename)
                    guard !RiskyFileTypes.isRisky(fileAt: file, mime: image.mime) else {
                        session.discard(file)
                        throw MessageImageError.unsafeToOpen
                    }
                    return file
                }
                openFile(file)
                return file
            case .download:
                let folder: URL = try downloads
                    ?? FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let session: AttachmentSession = self.session
                let file: URL = try await Background.run { try Self.save(image, in: folder, marking: session) }
                downloaded(file)
                return file
            }
        } catch {
            failed(error)
            return nil
        }
    }

    /// Get an image's bytes, type and file name from its address.
    ///
    /// - Parameters:
    ///   - url: `rimu-cid:`, `data:`, `http:` or `https:`.
    ///   - messageID: The message shown; `nil` for a draft.
    ///   - loader: Loads inline images.
    /// - Returns: The image.
    /// - Throws: `MessageImageError`, or the loader's or network's error.
    func load(url: URL, messageID: UInt64?, loader: CIDSchemeHandler.Loader) async throws -> MessageImageFile {
        let scheme: String = url.scheme?.lowercased() ?? ""
        let data: Data
        let mime: String
        var stem: String = "image"
        if scheme == CIDURL.scheme {
            guard let contentID = CIDURL.contentID(from: url) else {
                throw MessageImageError.unsupportedAddress
            }
            guard let image = try await loader(messageID, contentID) else {
                throw MessageImageError.notFound
            }
            data = image.data
            mime = image.mime.lowercased()
        } else if scheme == "data" || scheme == "http" || scheme == "https" {
            let (bytes, response): (Data, URLResponse) = try await fetch(url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw MessageImageError.notAnImage
            }
            data = bytes
            mime = (response.mimeType ?? "").lowercased()
            if scheme != "data" {
                let name: String = url.deletingPathExtension().lastPathComponent
                stem = name.isEmpty || name == "/" ? stem : name
            }
        } else {
            throw MessageImageError.unsupportedAddress
        }
        guard mime.hasPrefix("image/"), !data.isEmpty else {
            throw MessageImageError.notAnImage
        }
        guard data.count <= Self.maxBytes else {
            throw MessageImageError.tooLarge
        }
        return MessageImageFile(data: data, mime: mime, filename: "\(stem).\(Self.fileExtension(for: mime))")
    }

    /// The file extension for an image type.
    ///
    /// - Parameter mime: A lower-cased `image/…` type.
    /// - Returns: The system's preferred extension for the type; for a type
    ///   the system does not know, the subtype's letters and digits, or `img`.
    static func fileExtension(for mime: String) -> String {
        if let known = UTType(mimeType: mime)?.preferredFilenameExtension {
            return known
        }
        let subtype: String = String(mime.dropFirst("image/".count).prefix { $0.isASCII && ($0.isLetter || $0.isNumber) })
        return subtype.isEmpty ? "img" : subtype
    }

    /// Write an image into a folder under a name not yet taken
    /// (`photo.png`, then `photo 2.png`, …), quarantined. The file is written
    /// and marked in a hidden folder there and only then given its name, so
    /// when the mark cannot be set or does not take nothing is left.
    ///
    /// - Parameters:
    ///   - image: The image.
    ///   - folder: The folder.
    ///   - session: Marks the file as downloaded (see `AttachmentSession.saveMarked(_:in:install:)`).
    /// - Returns: The written file.
    /// - Throws: File system errors, or the quarantine's error.
    nonisolated static func save(_ image: MessageImageFile, in folder: URL, marking session: AttachmentSession) throws -> URL {
        let safe: String = AttachmentSession.sanitizedName(image.filename)
        let name: NSString = safe as NSString
        let stem: String = name.deletingPathExtension
        let ext: String = name.pathExtension
        return try session.saveMarked(image.data, in: folder) { written in
            for number in 1...999 {
                let candidate: String = number == 1 ? stem : "\(stem) \(number)"
                let file: URL = folder.appendingPathComponent(ext.isEmpty ? candidate : "\(candidate).\(ext)")
                do {
                    try AttachmentSession.install(written, at: file)
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    continue
                }
                return file
            }
            throw CocoaError(.fileWriteFileExists)
        }
    }
}
