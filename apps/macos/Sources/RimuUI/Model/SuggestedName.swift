import RimuCore

/// What Add Account's Name field starts as, so that it rarely has to be typed.
public enum SuggestedName {
    /// The name for a new account: the display name of the first account that
    /// has one (the name the user already sends mail under), else the full
    /// name of the Mac's user.
    ///
    /// - Parameters:
    ///   - accounts: The accounts already added, in order.
    ///   - userFullName: The full name of the Mac's user; empty when unknown.
    /// - Returns: The name on one line without outer spaces, or an empty string when neither is known.
    public static func forNewAccount(accounts: [AccountInfo], userFullName: String) -> String {
        let names: [String] = accounts.map(\.displayName) + [userFullName]
        return names.map { FormText.used(FormText.oneLine($0)) }.first { !$0.isEmpty } ?? ""
    }
}
