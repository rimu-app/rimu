import AppKit

/// Asks the person which folder to save attachments into.
@MainActor
public protocol AttachmentFolderPanel {
    /// Ask for a folder.
    ///
    /// - Parameter start: The folder the panel opens in.
    /// - Returns: The chosen folder, or `nil` when the person cancelled.
    func folder(startingIn start: URL) async -> URL?
}

/// Never asks and picks nothing (tests, snapshot runs).
public struct NoFolderPanel: AttachmentFolderPanel {
    /// Create one.
    public init() {}

    /// Returns `nil`, as if the person cancelled.
    ///
    /// - Parameter start: Unused.
    /// - Returns: `nil`.
    public func folder(startingIn start: URL) async -> URL? {
        nil
    }
}

/// The Mac's folder picker, with a "Save" button; folders can be created in it.
public struct SystemFolderPanel: AttachmentFolderPanel {
    /// Create one.
    public init() {}

    /// Show the folder picker.
    ///
    /// - Parameter start: The folder it opens in.
    /// - Returns: The chosen folder, or `nil` when the person cancelled.
    public func folder(startingIn start: URL) async -> URL? {
        let panel: NSOpenPanel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Save"
        panel.directoryURL = start
        let response: NSApplication.ModalResponse = await panel.begin()
        return response == .OK ? panel.url : nil
    }
}
