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
            keys.start { key in handle(key) }
        }
        .onDisappear { keys.stop() }
    }

    /// The card.
    private var card: some View {
        VStack(spacing: 0) {
            inputRow
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
            results
            footer
        }
        .frame(width: 640)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 32, y: 12)
    }

    /// Icon, query, context and the Esc keycap (padding 14/12/14/16, 10 apart).
    private var inputRow: some View {
        HStack(spacing: 10) {
            IconView(.command)
            TextField("", text: Binding(get: { model.palette.query }, set: { model.palette.query = $0 }),
                prompt: Text("Type a command or a mailbox").foregroundStyle(Palette.textTertiary))
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .tracking(Typography.titleTracking)
                .foregroundStyle(Palette.textPrimary)
                .focused($queryFocused)
                .accessibilityLabel("Command")
            if let context = model.palette.context {
                Text(context)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .frame(maxWidth: 220, alignment: .trailing)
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
            .frame(maxHeight: 320)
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
            Task { await model.runPaletteEntry(entry) }
        } label: {
            HStack(spacing: 10) {
                IconView(entry.icon)
                Text(entry.title)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let reason = entry.disabledReason {
                    Text(reason)
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(Palette.textTertiary)
                        .lineLimit(1)
                }
                if let shortcut = entry.shortcut {
                    Keycap(text: shortcut.count == 1 ? shortcut.lowercased() : shortcut)
                }
            }
            .opacity(entry.disabledReason == nil ? 1 : 0.5)
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .background(selected ? Palette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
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
            Text("Every action has a shortcut. Fuzzy match on name.")
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 16)
        .background(Palette.window)
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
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
                Task { await model.runPaletteEntry(entry) }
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
}

/// Delivers palette keys of the main window while the palette is open.
@MainActor
final class PaletteKeyMonitor {
    /// The main window.
    weak var window: NSWindow?
    /// The installed monitor.
    private var monitor: Any?

    /// Start listening.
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
