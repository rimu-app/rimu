import Foundation

/// What Quick Look shows over the main window.
extension AppModel {
    /// Show a copy written for it in Quick Look, in place of the one before, which is removed.
    ///
    /// - Parameter file: The copy.
    func showInQuickLook(_ file: URL) {
        let before: URL? = quickLookURL
        quickLookURL = file
        if let before, before != file {
            previewFiles.release(before)
        }
    }

    /// Quick Look closed, or its window did: the copy it showed is removed,
    /// and a preview still being written does not open it again.
    public func closeQuickLook() {
        previewFiles.begin()
        guard let file = quickLookURL else {
            return
        }
        quickLookURL = nil
        previewFiles.release(file)
    }
}
