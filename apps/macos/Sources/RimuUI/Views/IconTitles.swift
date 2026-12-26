import SwiftUI

/// Whether the icon buttons that have a caption show it under the icon.
private struct ShowsIconTitlesKey: EnvironmentKey {
    /// Icons only, where no window says otherwise.
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    /// Whether icon buttons show their captions ("Titles under icons",
    /// Settings › Appearance). Each window sets it for all its buttons at
    /// once, so a narrow window never mixes titled and plain ones.
    var showsIconTitles: Bool {
        get { self[ShowsIconTitlesKey.self] }
        set { self[ShowsIconTitlesKey.self] = newValue }
    }
}

/// Sizes of the titles under icons (Figma "62 · Titles under icons").
enum IconTitles {
    /// The narrowest reading pane that has room for titles, at the Default
    /// text size: the pinned header with its sender, a piece of the subject
    /// and seven titled buttons.
    static let paneNeeds: CGFloat = 660
    /// A titled button's narrowest width.
    static let minWidth: CGFloat = 40
    /// A titled button's height at a text size: the icon, the 1 pt gap and
    /// the 12 pt line, with 3 above and below.
    static var height: CGFloat { Metrics.scaled(16) + 1 + Metrics.scaled(12) + 6 }

    /// Whether a reading pane has room for titles at the active text size.
    ///
    /// - Parameter paneWidth: The pane's width, its side padding included.
    /// - Returns: Whether titles fit.
    static func fit(paneWidth: CGFloat) -> Bool {
        paneWidth >= Metrics.scaled(paneNeeds)
    }
}
