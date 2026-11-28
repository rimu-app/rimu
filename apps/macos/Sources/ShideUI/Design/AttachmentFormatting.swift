import Foundation

/// Icons, type labels and sizes for attachments.
public enum AttachmentFormatting {
    /// A human file size ("184 KB").
    ///
    /// - Parameter bytes: The size in bytes.
    /// - Returns: The text.
    public static func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    /// The chip's second line, "PDF · 184 KB": the file extension (else the
    /// MIME subtype) in capitals, then the size.
    ///
    /// - Parameters:
    ///   - mime: The MIME type.
    ///   - filename: The file name, possibly empty.
    ///   - size: The size in bytes.
    /// - Returns: The text.
    public static func meta(mime: String, filename: String, size: UInt64) -> String {
        let ext: String = (filename as NSString).pathExtension
        let type: String = ext.isEmpty ? (mime.split(separator: "/").last.map(String.init) ?? mime) : ext
        return "\(type.uppercased()) · \(self.size(size))"
    }

    /// The icon for a MIME type. The Figma set has only `image` and a generic
    /// document (`draft`), so everything that is not an image uses `draft`.
    ///
    /// - Parameter mime: The MIME type, any case.
    /// - Returns: The icon.
    public static func icon(forMIME mime: String) -> Icon {
        mime.lowercased().hasPrefix("image/") ? .image : .draft
    }
}
