import Foundation

/// Where a reply, reply all or forward is written (Settings › General ›
/// "Reply and forward in"). The raw value is what the preference stores.
public enum ReplyEditor: String, CaseIterable, Sendable {
    /// The box under the conversation; a compose window for mail that is
    /// not open. The default.
    case quickReply = "quick"
    /// A compose window.
    case fullEditor = "full"
    /// A compose window that opens in Zen.
    case zen

    /// The label in the pop-up button and its menu.
    public var title: String {
        switch self {
        case .quickReply:
            return "Quick reply"
        case .fullEditor:
            return "Full editor"
        case .zen:
            return "Full editor in Zen"
        }
    }
}
