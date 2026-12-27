/// Why an account's labels or folders can't be created, renamed, moved or deleted now.
public enum FolderChangeBlock: CaseIterable, Equatable, Sendable {
    /// Its server can't be reached.
    case offline
    /// Its sign-in was refused, or it was never signed in to on this Mac.
    case signIn

    /// The words under the disabled lines of a menu (Figma "Folder levels",
    /// "When labels can’t be changed").
    ///
    /// - Parameters:
    ///   - account: The account's name as the app shows it.
    ///   - usesLabels: Whether it has labels (Gmail) rather than folders.
    /// - Returns: The reason.
    public func reason(account: String, usesLabels: Bool) -> String {
        let folders: String = usesLabels ? "Labels" : "Folders"
        switch self {
        case .offline:
            return "\(folders) can’t be changed while \(account) is offline."
        case .signIn:
            return "\(folders) can’t be changed until you sign in to \(account) again."
        }
    }

    /// The menu item that helps.
    public var remedy: RowMenuItem {
        switch self {
        case .offline:
            return .tryAgain
        case .signIn:
            return .signInAgain
        }
    }
}
