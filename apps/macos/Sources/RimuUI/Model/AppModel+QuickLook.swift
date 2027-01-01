import Foundation

/// A window Quick Look can be shown over.
enum QuickLookHost: Hashable {
    /// The main window.
    case main
    /// The message window of a conversation (`MailTab.id`).
    case message(UUID)
}

/// What Quick Look shows, and over which window.
extension AppModel {
    /// The window a preview is asked for in: the message window with the
    /// keyboard, else the main window, else the newest message window.
    /// `nil` when none is open, so that nothing could show it.
    var previewOrigin: QuickLookHost? {
        if let focused = messageWindows.focused {
            return .message(focused.id)
        }
        return hasMainWindow ? .main : messageWindows.windows.last.map { .message($0.id) }
    }

    /// Show a copy written for it in Quick Look, in place of the one before,
    /// which is removed. The window that shows Quick Look keeps it, else the
    /// main window gets it, and without that the one it was asked for in.
    ///
    /// - Parameters:
    ///   - file: The copy.
    ///   - origin: The window the preview was asked for in, which is still open.
    func showInQuickLook(_ file: URL, from origin: QuickLookHost) {
        let before: URL? = quickLookURL
        if before == nil {
            quickLookHost = hasMainWindow ? .main : origin
        }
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
        quickLookHost = nil
        previewFiles.release(file)
    }

    /// The file Quick Look shows over a window.
    ///
    /// - Parameter host: The window.
    /// - Returns: The file; `nil` when it shows none, or shows it over another window.
    func quickLookFile(over host: QuickLookHost) -> URL? {
        quickLookHost == host ? quickLookURL : nil
    }

    /// A window closed: Quick Look goes with it when it was shown over it,
    /// and so does a preview that was asked for in it and is still being written.
    ///
    /// - Parameter host: The window.
    /// - Returns: Whether Quick Look was shown over it.
    @discardableResult
    func quickLookWindowClosed(_ host: QuickLookHost) -> Bool {
        if quickLookHost == host {
            closeQuickLook()
            return true
        }
        previewFiles.cancel(from: host)
        return false
    }
}
