import AppKit
import SwiftUI

/// The command palette (`⌘K`), after the Figma "Command palette": a 640 pt
/// card (radius 12, bg/elevated, border/subtle, shadow) over a bg/overlay
/// scrim; an input row (icon/command, the query in 17 pt, the context and an
/// Esc keycap), results under section headers as Palette rows, and a footer
/// of key hints. Up/Down move, Return runs, Esc or a click outside closes.
/// Unavailable entries are dimmed with their reason.
struct CommandPaletteView: View {
    /// The main window model.
    let model: AppModel
    /// Whether the query field has focus.
    @FocusState private var queryFocused: Bool
    /// Bumped on appear to focus the query field through AppKit: with a
    /// message open its web view holds the keyboard, and `@FocusState` alone
    /// cannot take it away (see `TextFieldFocuser`).
    @State private var focusToken: Int = 0
    /// Arrows, Return and Esc while the palette is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()

    /// Scrim and card.
    var body: some View {
        ZStack(alignment: .top) {
            Palette.overlay
                .ignoresSafeArea()
                .onTapGesture { model.palette.close() }
            card
                .padding(.top, 120)
        }
        .background(WindowReader { keys.window = $0 })
        .onAppear {
            queryFocused = true
            focusToken += 1
            keys.start { key in handle(key) }
        }
        .onDisappear { keys.stop() }
        // Focus stays in the query field, so the highlighted result is said aloud.
        .onChange(of: model.palette.selected?.id) { _, _ in
            if let entry = model.palette.selected {
                Announcer.say(Self.spoken(entry))
            }
        }
    }

    /// What is said when a result is highlighted: its title, the reason it
    /// is unavailable, and its shortcut in words.
    ///
    /// - Parameter entry: The result.
    /// - Returns: "Archive, E", "Reply, No message is open, R".
    static func spoken(_ entry: PaletteEntry) -> String {
        let trailing: [String] = [entry.disabledReason, entry.shortcut.map(MenuAccessibility.spokenKey)].compactMap { $0 }
        return MenuAccessibility.spokenTitle(entry.title, trailing: trailing.isEmpty ? nil : trailing.joined(separator: ", "))
    }

    /// The card.
    private var card: some View {
        VStack(spacing: 0) {
            inputRow
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
            results
            footer
        }
        .frame(width: Metrics.scaled(640))
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 32, y: 12)
        .menuAccessibility(label: "Command palette")
    }

    /// Icon, query, context and the Esc keycap (padding 14/12/14/16, 10 apart).
    private var inputRow: some View {
        HStack(spacing: 10) {
            IconView(.command, size: Metrics.scaled(16))
            TextField("", text: Binding(get: { model.palette.query }, set: { model.palette.query = $0 }),
                prompt: Text("Type a command or a mailbox").foregroundStyle(Palette.textTertiary))
                .textFieldStyle(.plain)
                .font(.system(size: Typography.size(17)))
                .tracking(Typography.titleTracking)
                .foregroundStyle(Palette.textPrimary)
                .focused($queryFocused)
                .background(TextFieldFocuser(token: focusToken))
                .accessibilityLabel("Command")
            if let context = model.palette.context {
                Text(context)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .frame(maxWidth: Metrics.scaled(220), alignment: .trailing)
            }
            Keycap(text: "Esc")
        }
        .padding(.top, 14)
        .padding(.bottom, 14)
        .padding(.leading, 16)
        .padding(.trailing, 12)
    }

    /// The ranked results under their section headers (padding 6/8/8/8).
    private var results: some View {
        let list: [PaletteEntry] = model.palette.results
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if list.isEmpty {
                        Text("No command or mailbox matches")
                            .font(Typography.body)
                            .foregroundStyle(Palette.textTertiary)
                            .padding(12)
                    }
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, entry in
                        if index == 0 || list[index - 1].section != entry.section {
                            Text(entry.section.rawValue)
                                .font(Typography.section)
                                .tracking(Typography.sectionTracking)
                                .foregroundStyle(Palette.textTertiary)
                                .padding(.top, 8)
                                .padding(.bottom, 4)
                                .padding(.leading, 12)
                        }
                        row(entry, index: index)
                            .id(entry.id)
                    }
                }
                .padding(.top, 6)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .frame(maxHeight: Metrics.scaled(320))
            .onChange(of: model.palette.highlighted) { _, index in
                if list.indices.contains(index) {
                    proxy.scrollTo(list[index].id)
                }
            }
        }
    }

    /// One Palette row: icon, label, the reason when unavailable, the keycap.
    ///
    /// - Parameters:
    ///   - entry: The entry.
    ///   - index: Its position.
    /// - Returns: The row.
    private func row(_ entry: PaletteEntry, index: Int) -> some View {
        let selected: Bool = index == model.palette.highlighted
        return Button {
            model.startPaletteEntry(entry)
        } label: {
            PaletteRowView(
                icon: entry.icon,
                title: entry.title,
                detail: entry.disabledReason,
                key: entry.shortcut.map { $0.count == 1 ? $0.lowercased() : $0 },
                state: selected ? .selected : .normal
            )
            .opacity(entry.disabledReason == nil ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { model.palette.highlight(index) }
        }
        .help(entry.disabledReason ?? entry.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// Key hints on bg/window with a top hairline (padding 8/16, 14 apart).
    private var footer: some View {
        HStack(spacing: 14) {
            hint("↑ ↓", "move")
            hint("Return", "run")
            hint("Esc", "close")
            Spacer(minLength: 8)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 16)
        .background(Palette.window)
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
        // Key hints: the keys work without them, and VoiceOver hears the highlighted result.
        .accessibilityHidden(true)
    }

    /// A keycap and what it does.
    ///
    /// - Parameters:
    ///   - key: The keys.
    ///   - action: What they do.
    /// - Returns: The hint.
    private func hint(_ key: String, _ action: String) -> some View {
        HStack(spacing: 5) {
            Keycap(text: key)
            Text(action)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
        }
    }

    /// Carry out a palette key.
    ///
    /// - Parameter key: The key.
    /// - Returns: Whether it was used.
    private func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .up:
            model.palette.move(by: -1)
        case .down:
            model.palette.move(by: 1)
        case .run:
            if let entry = model.palette.selected {
                model.startPaletteEntry(entry)
            }
        case .close:
            model.palette.close()
        }
        return true
    }
}

/// Keys the palette takes while open.
enum PaletteKey: Equatable {
    /// Up arrow.
    case up
    /// Down arrow.
    case down
    /// Return.
    case run
    /// Esc.
    case close

    /// The palette key for a key code.
    ///
    /// - Parameter keyCode: The hardware key code.
    /// - Returns: The key, or `nil` for typing keys.
    static func from(keyCode: UInt16) -> PaletteKey? {
        switch keyCode {
        case 126: return .up
        case 125: return .down
        case 36, 76: return .run
        case 53: return .close
        default:
            // Deliberate fallback: every other key types into the query.
            return nil
        }
    }

    /// Whether holding the key goes on: Up and Down do. Return chooses once:
    /// what it chose may open another menu, whose first row it must not take.
    var repeatsWhileHeld: Bool {
        switch self {
        case .up, .down: return true
        case .run, .close: return false
        }
    }
}

/// Delivers palette keys of the main window while the palette is open.
@MainActor
final class PaletteKeyMonitor {
    /// The main window.
    weak var window: NSWindow?
    /// The installed monitor.
    private var monitor: Any?

    /// Start listening. The repeats of a held Return or Esc are taken and do nothing.
    ///
    /// - Parameter handler: Returns `true` when it used the key.
    func start(handler: @escaping @MainActor (PaletteKey) -> Bool) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // AppKit calls local monitors on the main thread; NSEvent is just not marked Sendable.
            nonisolated(unsafe) let event: NSEvent = event
            let handled: Bool = MainActor.assumeIsolated {
                guard let window = self?.window, event.window === window,
                    let key = PaletteKey.from(keyCode: event.keyCode)
                else {
                    return false
                }
                if event.isARepeat, !key.repeatsWhileHeld {
                    return true
                }
                return handler(key)
            }
            return handled ? nil : event
        }
    }

    /// Stop listening.
    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }
}
