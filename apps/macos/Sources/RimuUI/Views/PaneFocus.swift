/// Which part of the main window has keyboard focus.
public enum PaneFocus: Hashable, Sendable {
    /// The search field; single-key shortcuts are off while it has focus.
    case search
    /// The message list; single-key shortcuts are on.
    case list
}
