import Foundation
import UniformTypeIdentifiers

/// A file in a drag, with its type.
public struct DroppedFile: Equatable, Sendable {
    /// The file.
    public let url: URL
    /// Its type, if known.
    public let type: UTType?

    /// A file with a known (or unknown) type.
    ///
    /// - Parameters:
    ///   - url: The file.
    ///   - type: Its type.
    public init(url: URL, type: UTType?) {
        self.url = url
        self.type = type
    }

    /// A file, typed from the file system, else from its extension.
    ///
    /// - Parameter url: The file.
    public init(url: URL) {
        let stored: UTType? = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        self.init(url: url, type: stored ?? UTType(filenameExtension: url.pathExtension))
    }

    /// Whether the file is an image (its type conforms to `public.image`).
    public var isImage: Bool {
        type?.conforms(to: .image) ?? false
    }
}

/// What a drag on the compose window carries, as far as the drop cares.
public struct DragContents: Equatable, Sendable {
    /// The dragged files (file URLs only).
    public let files: [DroppedFile]
    /// Whether the drag carries image data (PNG or TIFF, as from a browser).
    public let hasImageData: Bool

    /// Describe a drag.
    ///
    /// - Parameters:
    ///   - files: The dragged files.
    ///   - hasImageData: Whether image data is on the drag pasteboard.
    public init(files: [DroppedFile], hasImageData: Bool) {
        self.files = files
        self.hasImageData = hasImageData
    }
}

/// What a drop on the Markdown editor becomes. A dragged file never becomes
/// its path in the text.
public enum ComposeDropPlan: Equatable, Sendable {
    /// Files: images inline at the drop position, the others as attachments.
    case files(inline: [URL], attach: [URL])
    /// Image data without files: one inline image at the drop position.
    case inlineImageData
    /// Nothing for the compose model: the text view handles it (dragged text).
    case defaultHandling

    /// Whether the editor shows the drop highlight ("Drop to add") while the
    /// drag is over it: only for files.
    public var highlightsEditor: Bool {
        switch self {
        case .files:
            return true
        case .inlineImageData, .defaultHandling:
            return false
        }
    }

    /// Decide what a drop on the editor becomes.
    ///
    /// - Parameter contents: The drag.
    /// - Returns: Files win over image data; image data over text.
    public static func forEditor(_ contents: DragContents) -> ComposeDropPlan {
        if !contents.files.isEmpty {
            return .files(
                inline: contents.files.filter(\.isImage).map(\.url),
                attach: contents.files.filter { !$0.isImage }.map(\.url))
        }
        return contents.hasImageData ? .inlineImageData : .defaultHandling
    }
}
