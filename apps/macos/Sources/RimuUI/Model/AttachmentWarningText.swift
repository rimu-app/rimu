import Foundation

/// The words of the missing attachment warning (Figma "36 · Missing
/// attachment warning").
public enum AttachmentWarningText {
    /// The line under a draft that mentions a file and has none.
    ///
    /// - Parameter word: The word found, as the user wrote it.
    /// - Returns: "You wrote “attached”, but no file is attached."
    public static func line(_ word: String) -> String {
        "You wrote \u{201C}\(word)\u{201D}, but no file is attached."
    }

    /// The primary button's title.
    ///
    /// - Parameters:
    ///   - isRefused: Whether the last Send was held back by the warning.
    ///   - schedules: Whether that Send was a Send Later pick.
    /// - Returns: "Send", "Send Anyway" or "Schedule Anyway".
    public static func sendTitle(isRefused: Bool, schedules: Bool) -> String {
        guard isRefused else {
            return "Send"
        }
        return schedules ? "Schedule Anyway" : "Send Anyway"
    }
}

extension ComposeDraft {
    /// Whether the message carries a file, for the missing attachment
    /// warning: any attachment counts (files the user attached, files a
    /// forward carries, an image whose reference was deleted from the text,
    /// which goes out as a file) except images shown inside the message
    /// (pasted into the text, or shown by a forward's quoted original).
    public var hasAttachedFile: Bool {
        attachments.contains { !showsInline($0) }
    }
}
