import Foundation

/// Why the app could not start, where its window offers a way on (Figma
/// "Recovery"). Any other reason is shown as text in the main window.
public enum StartProblem: Equatable, Sendable {
    /// The database is damaged, or its recovery was interrupted; with the
    /// time of the newest backup Rimu made that can be read, if there is one.
    case damaged(backup: Date?)
    /// A newer Rimu wrote the database.
    case newerVersion
    /// There is not enough disk space.
    case diskFull

    /// The window's heading.
    var title: String {
        switch self {
        case .damaged:
            return "Rimu can’t open its database"
        case .newerVersion:
            return "Database from a newer Rimu"
        case .diskFull:
            return "Not enough disk space"
        }
    }

    /// The text under the heading.
    ///
    /// - Parameter locale: The locale to format the backup's time in.
    /// - Returns: The text.
    func detail(locale: Locale = .current) -> String {
        switch self {
        case .damaged(let backup?):
            return "The file is damaged. Mail downloads again from the server. Rules, templates, signatures and drafts "
                + "come from the backup of \(RelativeDateText.inSentence(backup, locale: locale))."
        case .damaged(nil):
            return "The file is damaged. Mail downloads again from the server. Rules, templates, signatures and drafts "
                + "are restored if they can be read."
        case .newerVersion:
            return "Update Rimu to open it."
        case .diskFull:
            return "Rimu needs about 200 MB to start."
        }
    }

    /// The primary button's title.
    ///
    /// - Parameter distribution: Where the app comes from, and so its updates.
    /// - Returns: The title.
    func actionTitle(in distribution: Distribution = .current) -> String {
        switch self {
        case .damaged:
            return "Restore"
        case .newerVersion:
            switch distribution {
            case .download: return "Check for Updates"
            case .appStore: return "Open App Store"
            }
        case .diskFull:
            return "Try Again"
        }
    }
}
