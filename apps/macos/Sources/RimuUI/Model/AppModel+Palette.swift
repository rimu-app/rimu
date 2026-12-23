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
    /// the reason), "Insert Template…", then "Go to" for smart mailboxes,
    /// accounts and folders.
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
        entries.append(
            PaletteEntry(
                id: "templates.insert", title: TemplateText.insert, icon: .book, shortcut: nil, section: .actions,
                action: .listTemplates, disabledReason: templateTarget == nil ? TemplateText.nothingWritten : nil))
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

    /// Run an entry from a click or the Return key. What it acts on is taken
    /// now, as `start` does: a Spotlight pick can come in front before the
    /// entry's task begins.
    ///
    /// - Parameter entry: The entry.
    /// - Returns: The entry's task.
    @discardableResult
    func startPaletteEntry(_ entry: PaletteEntry) -> Task<Void, Never> {
        let origin: ReplyOrigin = replyOrigin()
        let target: CommandTarget = commandTarget()
        let text: ComposeModel? = templateTarget
        return Task { await runPaletteEntry(entry, from: origin, on: target, into: text) }
    }

    /// Run an entry and close the palette; a disabled entry shows its reason instead.
    ///
    /// - Parameters:
    ///   - entry: The entry.
    ///   - origin: What a reply answers.
    ///   - target: What every other command acts on.
    ///   - text: The text a template goes into.
    private func runPaletteEntry(
        _ entry: PaletteEntry, from origin: ReplyOrigin, on target: CommandTarget, into text: ComposeModel?
    ) async {
        if let reason = entry.disabledReason {
            notice = "\(entry.title): \(reason)"
            return
        }
        palette.close()
        switch entry.action {
        case .command(let command):
            await perform(command, from: origin, on: target)
        case .goTo(let selection):
            await select(selection)
        case .listTemplates:
            await listTemplatesInPalette(for: text)
        case .insertTemplate(let id):
            guard let text else {
                return
            }
            if !text.templates.list.contains(where: { $0.id == id }) {
                // The list was read for another text, before this one came in front.
                await text.loadTemplates()
            }
            guard let template = text.templates.list.first(where: { $0.id == id }) else {
                return
            }
            await text.insertTemplate(template)
        }
    }

    /// The text being written that "Insert Template…" writes into: the open
    /// quick reply of the conversation on screen, else the compose window
    /// (Zen included) that had the keyboard last; `nil` when nothing is
    /// being written.
    var templateTarget: ComposeModel? {
        if let quick = activeReader.quickReply, quick.isOpen {
            return quick.compose
        }
        return compose.active
    }

    /// "Insert Template…": show the templates by name in the palette;
    /// choosing one inserts it. With no templates a notice says so. Nothing
    /// comes up when the user went on to another conversation or text, or
    /// opened the palette again, while the templates were read.
    ///
    /// - Parameter text: The text a template is wanted for.
    private func listTemplatesInPalette(for text: ComposeModel?) async {
        guard let text else {
            return
        }
        let openings: Int = palette.openings
        let shown: ReaderModel = activeReader
        let threadID: Int64? = shown.state.row?.threadId
        let list: [TemplateInfo] = await text.loadTemplates()
        guard palette.openings == openings, activeReader === shown, shown.state.row?.threadId == threadID, templateTarget === text else {
            return
        }
        guard !list.isEmpty else {
            notice = "\(TemplateText.insert): \(TemplateText.noneYet)"
            return
        }
        palette.open(entries: Self.templateEntries(list), context: TemplateText.insertContext)
    }

    /// The palette's rows for a list of templates.
    ///
    /// - Parameter templates: The templates, by name.
    /// - Returns: One row per template.
    static func templateEntries(_ templates: [TemplateInfo]) -> [PaletteEntry] {
        templates.map { template in
            PaletteEntry(
                id: "template.\(template.id)", title: template.name, icon: .book, shortcut: nil, section: .actions,
                action: .insertTemplate(template.id), disabledReason: nil)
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
