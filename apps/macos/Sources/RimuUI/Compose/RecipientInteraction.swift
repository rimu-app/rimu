import AppKit
import RimuCore
import SwiftUI

/// How the recipients of a window act on their draft: the full editor and
/// the quick reply differ only in how a field takes the keyboard and in what
/// happens when a drag begins.
@MainActor
struct RecipientInteraction {
    /// The draft.
    let model: ComposeModel
    /// Gives a field the keyboard.
    let takeKeyboard: (AddressField) -> Void
    /// Begins to drag a recipient: its position, its field, where it was
    /// taken and the pointer. Returns `false` when it cannot be.
    let beginDrag: (Int, AddressField, CGSize, CGPoint) -> Bool
    /// The recipients of a field were dropped in another one.
    let dropped: (AddressField, AddressField) -> Void

    /// What the mouse does to a recipient.
    ///
    /// - Parameters:
    ///   - index: Its position.
    ///   - field: Its field.
    /// - Returns: The actions.
    func mouse(_ index: Int, in field: AddressField) -> RecipientMouseActions {
        RecipientMouseActions(
            click: { click in
                model.clickRecipient(at: index, in: field, click)
                takeKeyboard(field)
            },
            beginDrag: { grab, point in beginDrag(index, field, grab, point) },
            drag: { model.dragRecipients(to: $0) },
            drop: { point in
                if let target = model.dropRecipients(at: point) {
                    dropped(field, target)
                }
            },
            cancel: { model.cancelRecipientDrag() },
            openMenu: { view, point in openMenu(index, in: field, over: view, at: point) })
    }

    /// Open the menu of the selected recipients at the pointer; one that is
    /// not selected is selected alone first. The menu is for these: once
    /// others are selected, or the field changed, its lines do nothing.
    ///
    /// - Parameters:
    ///   - index: The recipient under the pointer.
    ///   - field: Its field.
    ///   - view: The view over it.
    ///   - point: The pointer in the window, from the top left.
    private func openMenu(_ index: Int, in field: AddressField, over view: NSView, at point: CGPoint) {
        if !model.selectedRecipients(in: field).contains(index) {
            model.clickRecipient(at: index, in: field, .select)
        }
        takeKeyboard(field)
        let selection: RecipientSelection? = model.currentSelection
        let items: [RecipientMenuItem] = RecipientMenuItem.items(for: field, canMove: model.canMoveRecipients)
        let menu: TextMenuPanel.Menu = TextMenuPanel.Menu(
            opener: "recipients", rows: Self.rows(items, in: field, count: model.selectedRecipients(in: field).count),
            width: RowMenu.width(scale: Metrics.factor), name: "Menu",
            isCurrent: { model.currentSelection == selection }
        ) { id in
            guard let item = items.first(where: { Self.id(of: $0) == id }) else {
                return
            }
            if let target = model.chooseRecipientMenu(item) {
                takeKeyboard(target)
            }
        }
        TextMenuPanel.shared.open(menu, at: point, in: view.window)
    }

    /// The menu's lines: the fields to move to, a separator, Copy and Remove.
    ///
    /// - Parameters:
    ///   - items: The items.
    ///   - field: The recipients' field.
    ///   - count: How many are selected.
    /// - Returns: The lines.
    static func rows(_ items: [RecipientMenuItem], in field: AddressField, count: Int) -> [TextMenuRow] {
        items.enumerated().flatMap { index, item -> [TextMenuRow] in
            let row: TextMenuRow = .item(id(of: item), item.title(count: count), key: item.key(from: field))
            return item == .copy && index > 0 ? [.separator("separator"), row] : [row]
        }
    }

    /// What tells a menu line from the others.
    ///
    /// - Parameter item: The item.
    /// - Returns: The line's id.
    private static func id(of item: RecipientMenuItem) -> String {
        item.title(count: 1)
    }

    /// Move one recipient, for VoiceOver.
    ///
    /// - Parameters:
    ///   - index: Its position.
    ///   - field: Its field.
    ///   - target: The other field.
    func move(_ index: Int, from field: AddressField, to target: AddressField) {
        if model.moveRecipients(at: [index], from: field, to: target) {
            takeKeyboard(target)
        }
    }

    /// Whether a recipient's details may show: not over the suggestions or a menu, nor during a drag.
    var showsDetails: Bool {
        !model.suggester.isShowing && model.recipientDrag == nil && TextMenuPanel.shared.menu == nil
    }
}

extension RecipientChip {
    /// The person it stands for; one without an address for an entry that is not an address.
    var person: Person {
        let email: String = AddressList.address(in: entry) ?? ""
        return Person(name: label == email ? nil : label, email: email)
    }
}

extension View {
    /// Make a drawn recipient one that can be selected, dragged and
    /// right-clicked, faded while it is dragged, with the person's details on hover.
    ///
    /// - Parameters:
    ///   - interaction: How the window's recipients act.
    ///   - chip: The recipient.
    ///   - index: Its position.
    ///   - field: Its field.
    ///   - buttonWidth: The width at the right end left to the remove button.
    /// - Returns: The view.
    func recipient(
        _ interaction: RecipientInteraction, chip: RecipientChip, at index: Int, in field: AddressField,
        buttonWidth: CGFloat
    ) -> some View {
        opacity(interaction.model.isCarried(index, in: field) ? 0.35 : 1)
            .overlay(RecipientMouseArea(actions: interaction.mouse(index, in: field), buttonWidth: buttonWidth))
            .contactDetails(of: chip.person, tooltip: chip.entry, isAllowed: { interaction.showsDetails })
    }

    /// Offer VoiceOver the moves the mouse and the keys can make.
    ///
    /// - Parameters:
    ///   - interaction: How the window's recipients act.
    ///   - index: The recipient's position.
    ///   - field: Its field.
    /// - Returns: The view.
    func recipientMoveActions(_ interaction: RecipientInteraction, at index: Int, in field: AddressField) -> some View {
        accessibilityActions {
            if interaction.model.canMoveRecipients {
                ForEach(AddressField.allCases.filter { $0 != field }, id: \.self) { target in
                    Button("Move to \(target.label)") { interaction.move(index, from: field, to: target) }
                }
            }
        }
    }

    /// Report where a part of an address field is, for dropping recipients
    /// there: what its scroll view shows of it, as the rest is under other rows.
    ///
    /// - Parameters:
    ///   - zone: The part.
    ///   - model: The draft.
    /// - Returns: The view.
    func recipientZone(_ zone: RecipientZones.Zone, of model: ComposeModel) -> some View {
        onGeometryChange(for: CGRect.self, of: { $0.shownFrame }) { model.recipientZones.set($0, for: zone) }
            .onDisappear { model.recipientZones.set(nil, for: zone) }
    }
}

extension GeometryProxy {
    /// The view's frame in the window, less what its scroll view does not
    /// show of it; `.null` when it shows nothing.
    fileprivate var shownFrame: CGRect {
        let whole: CGRect = frame(in: .global)
        guard let shown = bounds(of: .scrollView) else {
            return whole
        }
        return whole.intersection(shown.offsetBy(dx: whole.minX, dy: whole.minY))
    }
}
