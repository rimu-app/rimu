import Foundation

/// How long the pointer rests on a control before its tooltip shows.
/// Many of Rimu's buttons are icons, so it is much shorter than AppKit's
/// own 1.5 seconds.
public enum TooltipDelay {
    /// The key AppKit reads the delay from. It is not documented; if AppKit
    /// stops reading it, tooltips come at the system's pace again.
    static let key: String = "NSInitialToolTipDelay"
    /// The delay in milliseconds.
    static let milliseconds: Int = 200

    /// Set the delay for this app only. AppKit reads it once, so this has to
    /// run before the first window. Nothing is stored, and a delay the user
    /// set with `defaults write` stays.
    ///
    /// - Parameter defaults: The app's defaults.
    public static func register(in defaults: UserDefaults = .standard) {
        defaults.register(defaults: [key: milliseconds])
    }
}
