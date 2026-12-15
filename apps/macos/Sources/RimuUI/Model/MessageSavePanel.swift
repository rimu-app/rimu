import AppKit

/// Asks the person where to save a message.
@MainActor
public protocol MessageSavePanel {
    /// Ask for a file to save to.
    ///
    /// - Parameter suggestedName: The file name offered.
    /// - Returns: The chosen file, or `nil` when the person cancelled.
    func destination(suggestedName: String) async -> URL?
}

/// Never asks and saves nowhere (tests, snapshot runs).
public struct NoSavePanel: MessageSavePanel {
    /// Create one.
    public init() {}

    /// Returns `nil`, as if the person cancelled.
    ///
    /// - Parameter suggestedName: Unused.
    /// - Returns: `nil`.
    public func destination(suggestedName: String) async -> URL? {
        nil
    }
}

/// The Mac's save panel.
public struct SystemSavePanel: MessageSavePanel {
    /// Create one.
    public init() {}

    /// Show the save panel with a name filled in.
    ///
    /// - Parameter suggestedName: The file name offered.
    /// - Returns: The chosen file, or `nil` when the person cancelled.
    public func destination(suggestedName: String) async -> URL? {
        let panel: NSSavePanel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        let response: NSApplication.ModalResponse = await panel.begin()
        return response == .OK ? panel.url : nil
    }
}
