import Foundation
import RimuCore

/// The command palette's entries and running them.
extension AppModel {
    /// Open the palette with entries for the current context.
    public func openPalette() {
        let context: String? = actionRow.map { "Actions for “\(MessageFormatting.subject(of: $0))”" }
        palette.open(entries: paletteEntries(), context: context)
    }

    /// Every palette entry: all commands (with shortcut and, when unavailable,
    /// the reason), then "Go to" for smart mailboxes, accounts and folders.
    ///
    /// - Returns: The entries in their natural order.
    public func paletteEntries() -> [PaletteEntry] {
        var entries: [PaletteEntry] = MailCommand.allCases.filter { $0.group != .selection }.map { command in
            PaletteEntry(
                id: "command.\(command)",
                title: currentTitle(of: command),
                icon: command.icon,
                shortcut: command.shortcutLabel(in: keymap.preset).isEmpty ? nil : command.shortcutLabel(in: keymap.preset),
                section: Self.paletteSection(of: command),
                action: .command(command),
                // The palette entry for the palette itself is listed for completeness only.
                disabledReason: command == .openCommandPalette ? "The palette is open" : unavailableReason(command)
            )
        }
        for smart in sidebar.smart {
            let selection: SidebarSelection = .smart(smart.kind)
            entries.append(goTo(selection, title: SmartMailboxText.title(of: smart.kind), icon: SmartMailboxText.icon(of: smart.kind)))
        }
        for section in sidebar.sections {
            if let inbox = section.inbox {
                entries.append(goTo(.mailbox(id: inbox.id), title: "\(section.name) Inbox", icon: .inbox))
            }
        }
        for section in sidebar.sections {
            for folder in section.folders {
                entries.append(
                    goTo(.mailbox(id: folder.id), title: MailboxOrdering.sidebarTitle(of: folder), icon: section.icon(of: folder)))
            }
        }
        return entries.sorted { lhs, rhs in
            let order: [PaletteSection] = PaletteSection.allCases
            return (order.firstIndex(of: lhs.section) ?? 0) < (order.firstIndex(of: rhs.section) ?? 0)
        }
    }

    /// Run an entry and close the palette; a disabled entry shows its reason instead.
    ///
    /// - Parameter entry: The entry.
    public func runPaletteEntry(_ entry: PaletteEntry) async {
        if let reason = entry.disabledReason {
            notice = "\(entry.title): \(reason)"
            return
        }
        palette.close()
        switch entry.action {
        case .command(let command):
            await perform(command)
        case .goTo(let selection):
            await select(selection)
        }
    }

    /// The palette section of a command.
    ///
    /// - Parameter command: The command.
    /// - Returns: Actions for mail and navigation, Settings for the app.
    static func paletteSection(of command: MailCommand) -> PaletteSection {
        switch command.group {
        case .message, .navigation, .writing:
            return .actions
        case .app, .selection:
            return .settings
        }
    }

    /// A "Go to" entry.
    ///
    /// - Parameters:
    ///   - selection: The sidebar row.
    ///   - title: Its name.
    ///   - icon: Its icon.
    /// - Returns: The entry.
    private func goTo(_ selection: SidebarSelection, title: String, icon: Icon) -> PaletteEntry {
        PaletteEntry(
            id: "goto.\(selection)",
            title: "Go to \(title)",
            icon: icon,
            shortcut: nil,
            section: .goTo,
            action: .goTo(selection),
            disabledReason: sidebar.selection == selection ? "Already shown" : nil
        )
    }
}
