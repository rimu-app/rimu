import AppKit
import UniformTypeIdentifiers

extension ThemePanels {
    /// The real panels: an open panel for one .json file and a save panel
    /// for "<name>.json", each as a sheet on the key window when there is one.
    @MainActor
    public static let live: ThemePanels = ThemePanels(
        chooseFile: {
            let panel: NSOpenPanel = NSOpenPanel()
            panel.allowedContentTypes = [.json]
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            return await run(panel) ? panel.url : nil
        },
        chooseSaveLocation: { suggested in
            let panel: NSSavePanel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = suggested
            return await run(panel) ? panel.url : nil
        }
    )

    /// Show a panel, as a sheet on the key window when there is one.
    ///
    /// - Parameter panel: The panel.
    /// - Returns: Whether the user confirmed.
    @MainActor
    private static func run(_ panel: NSSavePanel) async -> Bool {
        guard let window = NSApp.keyWindow else {
            return panel.runModal() == .OK
        }
        return await withCheckedContinuation { continuation in
            panel.beginSheetModal(for: window) { response in
                continuation.resume(returning: response == .OK)
            }
        }
    }
}
