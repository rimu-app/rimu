import AppKit
import RimuCore
import SwiftUI

/// Shows a person's details once the pointer has rested on their name for
/// half a second, in a window of its own (a child of the name's window, as
/// `RecipientSuggestionsPanelController` does for suggestions), under the
/// name, 4 below. The panel takes neither the keyboard nor the mouse. It
/// goes when the pointer leaves, and on any key, click or scrolling, and
/// then stays away until the pointer comes back.
@MainActor
final class ContactDetailsPanel {
    /// The app's panel: one card at a time.
    static let shared: ContactDetailsPanel = ContactDetailsPanel()

    /// How long the pointer rests before the card shows.
    var delay: Duration = .milliseconds(500)
    /// Whether a window may show the card; tests, whose windows are never in front, replace it.
    var isInFront: @MainActor (NSWindow) -> Bool = { $0.isKeyWindow }
    /// The card on the screen, if any.
    private(set) var card: ContactCard?
    /// The waiting and reading before a card shows; exposed so tests can await it.
    private(set) var task: Task<Void, Never>?
    /// The panel, once a card was shown.
    private(set) var panel: NSPanel?
    /// The name the pointer is on.
    private weak var anchor: NSView?
    /// The monitor for what ends the card, while one shows or is about to.
    private var monitor: Any?

    /// The pointer came to rest on a name.
    ///
    /// - Parameters:
    ///   - anchor: The view behind the name.
    ///   - person: Who it is.
    ///   - lookup: Where the details come from.
    ///   - isAllowed: Asked before the card shows: `false` while something
    ///     else is open there (the suggestions) or recipients are dragged.
    func pointerEntered(
        _ anchor: NSView, person: Person, lookup: ContactLookup, isAllowed: @escaping @MainActor () -> Bool
    ) {
        dismiss()
        self.anchor = anchor
        watch()
        task = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let card = await lookup.card(for: person), !Task.isCancelled, isAllowed() else {
                return
            }
            self?.show(card)
        }
    }

    /// The pointer left a name.
    ///
    /// - Parameter anchor: The view behind it.
    func pointerLeft(_ anchor: NSView) {
        if self.anchor === anchor {
            dismiss()
        }
    }

    /// Take the card off the screen, or do not show the one to come.
    func dismiss() {
        task?.cancel()
        task = nil
        anchor = nil
        card = nil
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
    }

    /// Show a card under the name.
    ///
    /// - Parameter card: The card.
    private func show(_ card: ContactCard) {
        guard let anchor, let parent = anchor.window, isInFront(parent), !anchor.visibleRect.isEmpty else {
            dismiss()
            return
        }
        let margin: NSEdgeInsets = RecipientSuggestionsPanelController.shadowMargin
        let content: NSHostingView = NSHostingView(
            rootView: ContactDetailsCard(card: card)
                .padding(EdgeInsets(top: margin.top, leading: margin.left, bottom: margin.bottom, trailing: margin.right)))
        let whole: CGSize = content.fittingSize
        let size: CGSize = CGSize(
            width: whole.width - margin.left - margin.right, height: whole.height - margin.top - margin.bottom)
        let placement: PopoverPlacement = PopoverPlacement.place(
            anchor: parent.convertToScreen(anchor.convert(anchor.bounds, to: nil)), size: size,
            within: (parent.screen ?? NSScreen.main)?.visibleFrame ?? parent.frame,
            gap: RecipientSuggestionsPanelController.gap, minimumHeight: size.height)
        let panel: NSPanel = self.panel ?? RecipientSuggestionsPanelController.makePanel()
        panel.ignoresMouseEvents = true
        panel.contentView = content
        panel.appearance = parent.effectiveAppearance
        panel.setFrame(
            CGRect(
                x: placement.frame.minX - margin.left, y: placement.frame.minY - margin.bottom,
                width: whole.width, height: whole.height),
            display: true)
        parent.addChildWindow(panel, ordered: .above)
        self.panel = panel
        self.card = card
    }

    /// Watch for a key, a click or scrolling, which end the card.
    private func watch() {
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] event in
            // AppKit calls local monitors on the main thread.
            MainActor.assumeIsolated { self?.dismiss() }
            return event
        }
    }
}

/// The lookup of the window, for the names in it.
private struct ContactLookupKey: EnvironmentKey {
    /// Without one, names keep their plain tooltips.
    static let defaultValue: ContactLookup? = nil
}

extension EnvironmentValues {
    /// Where the details of the people named in this window come from; `nil` shows none.
    var contactLookup: ContactLookup? {
        get { self[ContactLookupKey.self] }
        set { self[ContactLookupKey.self] = newValue }
    }
}

extension View {
    /// Show a person's details while the pointer rests on this view, in
    /// place of a tooltip.
    ///
    /// - Parameters:
    ///   - person: The person; one without an address has only the tooltip.
    ///   - tooltip: The tooltip where there are no details; empty for none.
    ///   - isAllowed: Whether they may show now.
    /// - Returns: The view.
    func contactDetails(
        of person: Person, tooltip: String, isAllowed: @escaping @MainActor () -> Bool = { true }
    ) -> some View {
        modifier(ContactDetailsHover(person: person, tooltip: tooltip, isAllowed: isAllowed))
    }
}

/// Follows the pointer over a name for `ContactDetailsPanel`.
private struct ContactDetailsHover: ViewModifier {
    /// Who it is.
    let person: Person
    /// The tooltip where there are no details.
    let tooltip: String
    /// Whether the details may show now.
    let isAllowed: @MainActor () -> Bool
    /// The window's lookup.
    @Environment(\.contactLookup) private var lookup: ContactLookup?
    /// The view behind the name.
    @State private var anchor: ContactAnchor = ContactAnchor()

    /// The name with its details, or with its tooltip.
    ///
    /// - Parameter content: The name.
    /// - Returns: The view.
    func body(content: Content) -> some View {
        let lookup: ContactLookup? = person.email.isEmpty ? nil : self.lookup
        content
            .background(ContactAnchorView(anchor: anchor))
            .help(lookup == nil ? tooltip : "")
            .onHover { inside in
                guard let lookup, let view = anchor.view else {
                    return
                }
                if inside {
                    ContactDetailsPanel.shared.pointerEntered(view, person: person, lookup: lookup, isAllowed: isAllowed)
                } else {
                    ContactDetailsPanel.shared.pointerLeft(view)
                }
            }
    }
}

/// Holds the view behind a name.
@MainActor
private final class ContactAnchor {
    /// The view, while it is on screen.
    weak var view: NSView?
}

/// Lays an invisible view behind a name, to know where it is on the screen.
private struct ContactAnchorView: NSViewRepresentable {
    /// Receives the view.
    let anchor: ContactAnchor

    /// Create the view.
    ///
    /// - Parameter context: Unused.
    /// - Returns: The view.
    func makeNSView(context: Context) -> AnchorView {
        let view: AnchorView = AnchorView()
        anchor.view = view
        return view
    }

    /// Nothing to update.
    ///
    /// - Parameters:
    ///   - view: The view.
    ///   - context: Unused.
    func updateNSView(_ view: AnchorView, context: Context) {}

    /// The card goes with its name.
    ///
    /// - Parameters:
    ///   - view: The view.
    ///   - coordinator: Unused.
    static func dismantleNSView(_ view: AnchorView, coordinator: ()) {
        ContactDetailsPanel.shared.pointerLeft(view)
    }

    /// A view that takes no clicks.
    final class AnchorView: NSView {
        /// Never the target of a click.
        ///
        /// - Parameter point: The point tested.
        /// - Returns: `nil`.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}
