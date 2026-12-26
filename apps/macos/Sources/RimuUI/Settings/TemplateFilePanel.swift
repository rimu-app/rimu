import AppKit

/// The file panel of the template editor's "Attach File".
@MainActor
enum TemplateFilePanel {
    /// Let the user choose files, in a sheet on the key window when there is
    /// one: Save is out of reach until the panel is answered.
    ///
    /// - Returns: The chosen files; none on Cancel.
    static func choose() async -> [URL] {
        let panel: NSOpenPanel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        guard let window = NSApp.keyWindow else {
            return panel.runModal() == .OK ? panel.urls : []
        }
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : []
    }
}
