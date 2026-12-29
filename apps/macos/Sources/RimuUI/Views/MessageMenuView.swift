import SwiftUI

/// The "More" button of a message's sender row (Figma "Copy as Markdown", "A
/// \"More\" button"): an icon button like its neighbours, in its Active state
/// while its menu is open. The menu hangs 4 below it, right edges aligned,
/// drawn by the message card above everything else (`CardPopover`).
struct MoreMessageButton: View {
    /// The window model.
    let model: AppModel
    /// The reader showing the message.
    let reader: ReaderModel
    /// The message.
    let messageID: UInt64

    /// The button's frame (global), where a click is not "outside" the menu.
    @State private var buttonFrame: CGRect = .zero

    /// The message's menu while it is open.
    private var menu: MessageMenuState? {
        reader.messageMenu.flatMap { $0.messageID == messageID ? $0 : nil }
    }

    /// The button; the card draws its menu.
    var body: some View {
        IconButton(icon: .more, title: "More", caption: "More", isActive: menu != nil) {
            reader.toggleMessageMenu(for: messageID)
        }
        .menuOpenerAccessibility(isOpen: menu != nil)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { buttonFrame = $0 }
        .cardPopover(
            isOpen: menu != nil,
            offset: CGSize(width: buttonFrame.width - MessageMenuView.width, height: buttonFrame.height + 4)
        ) {
            if let menu {
                MessageMenuView(model: model, reader: reader, menu: menu, anchor: buttonFrame)
            }
        }
    }
}

/// A message's "More" menu: the right-click menu's card, 292 wide. Up and
/// Down move the highlight, Return or a click chooses, Esc or a click
/// outside it (and outside the button) closes it.
struct MessageMenuView: View {
    /// The menu's width.
    static var width: CGFloat { TextScale.scaled(MessageMenu.width, by: Metrics.factor) }

    /// The window model.
    let model: AppModel
    /// The reader whose menu it is.
    let reader: ReaderModel
    /// The open menu.
    let menu: MessageMenuState
    /// The button's frame (global), where a click is not "outside".
    let anchor: CGRect
    /// The keys while the menu is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()
    /// Closes the menu on a click away.
    @State private var clicks: OutsideClickMonitor = OutsideClickMonitor()

    /// The menu card.
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(menu.entries.enumerated()), id: \.offset) { index, entry in
                switch entry {
                case .item(let item):
                    let key: String = item.command.shortcutLabel(in: model.keymap.preset)
                    MenuCardRow(
                        title: item.command.title, key: key.isEmpty ? nil : key, isHighlighted: menu.highlighted == index,
                        focusesOnOpen: index == 0,
                        onHover: { reader.highlightMessageMenu(index) },
                        onChoose: { model.startMessageMenu(item, in: reader) })
                case .separator:
                    MenuCardSeparator()
                }
            }
        }
        .menuCard(width: Self.width)
        // A click between the lines is not a click on what is under the menu.
        .swallowsRowTap()
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
            clicks.insideFrames = [frame, anchor]
        }
        .background(WindowReader { window in
            keys.window = window
            clicks.window = window
        })
        .onAppear {
            keys.start { key in handle(key) }
            clicks.start { reader.closeMessageMenu() }
        }
        .onDisappear {
            keys.stop()
            clicks.stop()
            // Another tab came in front: the menu does not come back with this one.
            reader.closeMessageMenu()
        }
        .menuAccessibility(label: "More")
    }

    /// Move the highlight, choose or close.
    ///
    /// - Parameter key: The key pressed.
    /// - Returns: `true`: the menu takes every one of these keys.
    private func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .up:
            reader.moveMessageMenuHighlight(by: -1)
        case .down:
            reader.moveMessageMenuHighlight(by: 1)
        case .run:
            if let item = reader.messageMenu?.highlightedItem {
                model.startMessageMenu(item, in: reader)
            }
        case .close:
            reader.closeMessageMenu()
        }
        return true
    }
}
