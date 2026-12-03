import AppKit
import Foundation

/// Development aid for `KITTE_SNAPSHOT_SENDERS=<state>` (with
/// `KITTE_SNAPSHOT_SETTINGS="remote content"`): fills Settings › Remote
/// content › "ALWAYS LOAD FOR" with the Figma frames' sample senders and
/// filter text, in memory only (no rule is stored).
@MainActor
enum RemoteSendersSnapshotSample {
    /// A Figma "08 · Settings" Remote content frame.
    enum State: Equatable {
        /// "Many senders" (236:31912): ten senders, the idle field.
        case many
        /// "Filtering" (236:32029): ten senders, "noreply" typed, field focused.
        case filtering
        /// "No matches" (236:32104): ten senders, "stripe" typed, field focused.
        case noMatches
        /// The short list (121:9449): three senders, no field.
        case short

        /// The state for its environment name.
        ///
        /// - Parameter name: `many`, `filtering`, `no-matches` or `short`.
        init?(name: String) {
            switch name {
            case "many": self = .many
            case "filtering": self = .filtering
            case "no-matches": self = .noMatches
            case "short": self = .short
            default: return nil  // An open-ended environment value: anything else is no sample.
            }
        }
    }

    /// The ten senders of the "Many senders" frame.
    static let manySenders: [String] = [
        "approvals@docs.example", "hello@northside.example", "news@thisweekinrust.example",
        "no-reply@airline.example", "noreply@github.example", "noreply@linear.example",
        "noreply@wise.example", "notifications@figma.example", "receipts@fastmail.example",
        "updates@bank.example",
    ]

    /// The three senders of the short list frame.
    static let shortSenders: [String] = [
        "hello@northside.example", "news@thisweekinrust.example", "receipts@fastmail.example",
    ]

    /// Show a frame's senders and filter text in the open pane; for the
    /// focused frames, give the field the keyboard once it is on screen.
    ///
    /// - Parameters:
    ///   - state: The frame.
    ///   - senders: The pane's model.
    static func show(_ state: State, in senders: RemoteSendersModel) async {
        switch state {
        case .many:
            senders.addresses = SenderFilter.sorted(manySenders)
            senders.filterText = ""
        case .filtering:
            senders.addresses = SenderFilter.sorted(manySenders)
            senders.filterText = "noreply"
            await focusWhenShown(senders)
        case .noMatches:
            senders.addresses = SenderFilter.sorted(manySenders)
            senders.filterText = "stripe"
            await focusWhenShown(senders)
        case .short:
            senders.addresses = SenderFilter.sorted(shortSenders)
            senders.filterText = ""
        }
    }

    /// Give the field the keyboard after the pane has drawn it (a field made
    /// with the token already bumped would not take it), with the caret after
    /// the text as when typed (focusing selects it all).
    ///
    /// - Parameter senders: The pane's model.
    private static func focusWhenShown(_ senders: RemoteSendersModel) async {
        try? await Task.sleep(for: .seconds(0.5))
        senders.focusFilter()
        try? await Task.sleep(for: .seconds(0.5))
        for window: NSWindow in NSApp.windows {
            if let editor = window.firstResponder as? NSTextView {
                editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            }
        }
    }
}
