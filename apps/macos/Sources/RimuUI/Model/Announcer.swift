import AppKit

/// Speaks short messages to assistive technology (VoiceOver): what an
/// undo bar, a toast or a notice says, a send that failed, the row the
/// list cursor moved to. Nothing is drawn; with no assistive technology
/// running the system drops the request.
@MainActor
public enum Announcer {
    /// How a message is handed to the system. Tests replace it to record
    /// what was said.
    public static var post: @MainActor (String) -> Void = { text in
        // No application object: a test run, where nothing listens.
        guard let app: NSApplication = NSApp else {
            return
        }
        let element: Any = app.mainWindow ?? app.keyWindow ?? app
        NSAccessibility.post(
            element: element, notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }

    /// Say a message; an empty one is not said.
    ///
    /// - Parameter text: The words, as a person would read them.
    public static func say(_ text: String) {
        let trimmed: String = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        post(trimmed)
    }
}
