import AppKit
import RimuCore
import SwiftUI

/// The menu that chooses how the IMAP connection is encrypted: "TLS" and
/// "STARTTLS" in the app's menu style, a check on the current one.
enum ImapSecurityMenu {
    /// Both ways, in the menu's order.
    static let all: [ImapSecurity] = [.tls, .startTls]
    /// The menu's width.
    static let width: CGFloat = 128
    /// Identifies the button among the open menu's possible openers.
    static let opener: String = "imap-security"
    /// What VoiceOver names the button and the menu.
    static let name: String = "IMAP security"

    /// The name of a security, which is also its line's id.
    ///
    /// - Parameter security: The security.
    /// - Returns: "TLS" or "STARTTLS".
    static func title(_ security: ImapSecurity) -> String {
        switch security {
        case .tls:
            return "TLS"
        case .startTls:
            return "STARTTLS"
        }
    }

    /// The security of a line.
    ///
    /// - Parameter id: The line's id.
    /// - Returns: The security, or `nil` for no line of this menu.
    static func security(id: String) -> ImapSecurity? {
        all.first { title($0) == id }
    }

    /// The menu's lines.
    ///
    /// - Parameter current: The current security.
    /// - Returns: One line for each.
    static func rows(current: ImapSecurity) -> [TextMenuRow] {
        all.map { .choice(title($0), title($0), checked: $0 == current) }
    }

    /// Open the menu under the button, or close it when it is open.
    ///
    /// - Parameters:
    ///   - anchor: The button's view.
    ///   - current: The current security.
    ///   - onChoose: Called with the chosen security.
    @MainActor
    static func toggle(anchor: NSView, current: ImapSecurity, onChoose: @escaping @MainActor (ImapSecurity) -> Void) {
        let menu: TextMenuPanel.Menu = TextMenuPanel.Menu(
            opener: opener, rows: rows(current: current), width: width, name: name,
            onChoose: { id in
                if let chosen = security(id: id) {
                    onChoose(chosen)
                }
            })
        TextMenuPanel.shared.toggle(menu, highlighted: title(current), anchor: anchor)
    }
}

/// The security at the end of the IMAP server's row: the word and a small
/// arrow, a button that opens the menu.
struct ImapSecurityButton: View {
    /// The current security.
    let security: ImapSecurity
    /// Called with the chosen security.
    let onChoose: @MainActor (ImapSecurity) -> Void

    /// The view the menu is placed at.
    @State private var anchor: MenuAnchor = MenuAnchor()

    /// The word and, 4 pt after it, a 12 pt chevron-down.
    var body: some View {
        Button {
            guard let view = anchor.view else {
                return
            }
            ImapSecurityMenu.toggle(anchor: view, current: security, onChoose: onChoose)
        } label: {
            HStack(spacing: 4) {
                Text(ImapSecurityMenu.title(security))
                IconView(.chevronDown, size: Metrics.scaled(12), color: Palette.textSecondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(MenuAnchorReader(anchor: anchor, opener: ImapSecurityMenu.opener))
        .accessibilityLabel(ImapSecurityMenu.name)
        .accessibilityValue(ImapSecurityMenu.title(security))
        .menuOpenerAccessibility(isOpen: TextMenuPanel.shared.opener == ImapSecurityMenu.opener)
    }
}
