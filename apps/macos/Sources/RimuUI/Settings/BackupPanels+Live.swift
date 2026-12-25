import AppKit
import UniformTypeIdentifiers

extension BackupPanels {
    /// The real panels: an open panel for one backup file and a save panel,
    /// each as a sheet on the key window when there is one.
    public static let live: BackupPanels = BackupPanels(
        chooseFile: {
            let panel: NSOpenPanel = NSOpenPanel()
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            panel.allowedContentTypes = backupType
            return await run(panel) ? panel.url : nil
        },
        chooseSaveLocation: { suggested in
            let panel: NSSavePanel = NSSavePanel()
            panel.nameFieldStringValue = suggested
            panel.allowedContentTypes = backupType
            panel.message = BackupText.exportNote
            return await run(panel) ? panel.url : nil
        }
    )

    /// The type of backup files, known by their extension.
    private static var backupType: [UTType] {
        UTType(filenameExtension: BackupText.fileExtension).map { [$0] } ?? []
    }

    /// Show a panel, as a sheet on the key window when there is one.
    ///
    /// - Parameter panel: The panel.
    /// - Returns: Whether the user confirmed.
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
