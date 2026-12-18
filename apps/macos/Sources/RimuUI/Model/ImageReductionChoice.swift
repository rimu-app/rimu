import Foundation

/// The "Reduce file size" choice of one image of a draft, as its chip and
/// its menu show it.
public struct ImageReductionChoice: Equatable, Sendable {
    /// What is known of the reduced copy.
    public enum Measure: Equatable, Sendable {
        /// Still being made: its size is not known yet.
        case measuring
        /// It would not be smaller than the file: the original is sent.
        case noSaving
        /// It is this large and of this type.
        case reduced(bytes: Int, format: ReducedImageFormat)
    }

    /// Whether the person chose to send the image reduced.
    public let isChosen: Bool
    /// The size of the original file in bytes.
    public let originalBytes: Int
    /// What is known of the reduced copy.
    public let measure: Measure

    /// Create a choice.
    ///
    /// - Parameters:
    ///   - isChosen: Whether the person chose to send the image reduced.
    ///   - originalBytes: The size of the original file.
    ///   - measure: What is known of the reduced copy.
    public init(isChosen: Bool, originalBytes: Int, measure: Measure) {
        self.isChosen = isChosen
        self.originalBytes = originalBytes
        self.measure = measure
    }

    /// Whether reducing can be chosen: not when it saves nothing.
    public var canChoose: Bool {
        switch measure {
        case .measuring, .reduced:
            return true
        case .noSaving:
            return false
        }
    }

    /// Whether the menu shows the image as reduced: chosen, and not known
    /// to save nothing.
    public var isOn: Bool {
        isChosen && canChoose
    }

    /// The size of the reduced copy in bytes, once known.
    public var reducedBytes: Int? {
        switch measure {
        case .measuring, .noSaving:
            return nil
        case .reduced(let bytes, _):
            return bytes
        }
    }

    /// The size and type the image is sent with when it goes out reduced:
    /// set when reducing is chosen and the copy is measured and smaller.
    public var sent: (bytes: Int, format: ReducedImageFormat)? {
        guard isChosen, case .reduced(let bytes, let format) = measure else {
            return nil
        }
        return (bytes, format)
    }
}

/// The words about "Reduce file size" on the chips and in the menus.
public enum ImageReductionText {
    /// The menu line of an image shown in the text.
    public static let reduce: String = "Reduce file size"
    /// The pop-up value and menu line of an attached image sent as it is.
    public static let original: String = "Original"
    /// The pop-up value and menu line of an attached image sent reduced.
    public static let reduced: String = "Reduced"
    /// What VoiceOver names the attached image's pop-up button and menu.
    public static let fileSize: String = "File size"

    /// The file an image is sent as.
    public struct SentFile: Equatable, Sendable {
        /// The file name.
        public let filename: String
        /// The MIME type.
        public let mime: String
        /// The size in bytes.
        public let bytes: Int
    }

    /// The file an image is sent as: its reduced copy when that is chosen,
    /// measured and smaller (with the new type's extension when the type
    /// changed), the file itself otherwise.
    ///
    /// - Parameters:
    ///   - attachment: The image.
    ///   - reduction: Its choice, or `nil` when the option is not offered.
    /// - Returns: The name, type and size.
    public static func sentFile(of attachment: ComposeAttachment, reduction: ImageReductionChoice?) -> SentFile {
        guard let sent = reduction?.sent else {
            return SentFile(filename: attachment.filename, mime: attachment.mime, bytes: attachment.data.count)
        }
        let copy: ReducedImage = ReducedImage(data: Data(), format: sent.format)
        return SentFile(filename: copy.filename(for: attachment.filename), mime: sent.format.mime, bytes: sent.bytes)
    }

    /// The size at the right of the "Reduce file size" line and of the
    /// "Reduced" line: the reduced copy's; the original's when reducing
    /// saves nothing; none while the copy is being made.
    ///
    /// - Parameter reduction: The choice.
    /// - Returns: The text ("420 KB"), or `nil` for none.
    public static func reducedSize(_ reduction: ImageReductionChoice) -> String? {
        switch reduction.measure {
        case .measuring:
            return nil
        case .noSaving:
            return AttachmentFormatting.size(UInt64(reduction.originalBytes))
        case .reduced(let bytes, _):
            return AttachmentFormatting.size(UInt64(bytes))
        }
    }

    /// The second line of an attachment chip: "PNG · 1.8 MB", or
    /// "PNG · 420 KB, was 1.8 MB" for an image sent reduced, then
    /// "shown in the text" for an image the text shows.
    ///
    /// - Parameters:
    ///   - attachment: The attachment.
    ///   - reduction: Its choice, or `nil` when the option is not offered.
    ///   - inline: Whether the text shows the image.
    /// - Returns: The line.
    public static func chipMeta(of attachment: ComposeAttachment, reduction: ImageReductionChoice?, inline: Bool) -> String {
        let sent: SentFile = sentFile(of: attachment, reduction: reduction)
        var meta: String = AttachmentFormatting.meta(mime: sent.mime, filename: sent.filename, size: UInt64(sent.bytes))
        if reduction?.sent != nil {
            meta += ", was \(AttachmentFormatting.size(UInt64(attachment.data.count)))"
        }
        return inline ? "\(meta) · shown in the text" : meta
    }
}
