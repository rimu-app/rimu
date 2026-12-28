import AppKit

/// Selecting the recipients of an address field and moving them to another
/// one, by keyboard, by menu and by dragging.
extension ComposeModel {
    // MARK: Selecting

    /// The selection, while the field still holds what was selected.
    var currentSelection: RecipientSelection? {
        guard let selection = recipientSelection,
            selection.entries == RecipientTokens.committed(addresses(selection.field))
        else {
            return nil
        }
        return selection
    }

    /// Whether any recipient is selected.
    var hasRecipientSelection: Bool {
        currentSelection != nil
    }

    /// The selected recipients of a field.
    ///
    /// - Parameter field: The field.
    /// - Returns: Their positions.
    func selectedRecipients(in field: AddressField) -> Set<Int> {
        currentSelection.flatMap { $0.field == field ? $0.indexes : nil } ?? []
    }

    /// Click a recipient.
    ///
    /// - Parameters:
    ///   - index: Its position.
    ///   - field: Its field.
    ///   - click: What the click does.
    func clickRecipient(at index: Int, in field: AddressField, _ click: RecipientClick) {
        let entries: [String] = RecipientTokens.committed(addresses(field))
        guard entries.indices.contains(index) else {
            return
        }
        suggester.dismiss()
        guard var selection = currentSelection, selection.field == field else {
            recipientSelection = RecipientSelection(field: field, entries: entries, indexes: [index])
            return
        }
        selection.click(index, click)
        recipientSelection = selection.indexes.isEmpty ? nil : selection
    }

    /// Select nothing.
    func clearRecipientSelection() {
        if recipientSelection != nil {
            recipientSelection = nil
        }
    }

    /// Handle a recipient key while an address field has the keyboard.
    /// Without a selection only Left before the typed text does something:
    /// it selects the last recipient.
    ///
    /// - Parameters:
    ///   - press: The key and where the caret is.
    ///   - field: The field.
    /// - Returns: What the key did.
    func handleRecipientKey(_ press: RecipientKeyPress, typingIn field: AddressField) -> RecipientKeyOutcome {
        guard var selection = currentSelection, selection.field == field else {
            switch press.key {
            case .previous where press.caretAtStart && !chips(in: field).isEmpty:
                clickRecipient(at: chips(in: field).count - 1, in: field, .select)
                return .handled
            case .previous, .next, .moveUp, .moveDown, .remove, .copy:
                return .ignored
            }
        }
        switch press.key {
        case .previous(let extending):
            _ = selection.move(by: -1, extending: extending)
            recipientSelection = selection
        case .next(let extending):
            recipientSelection = selection.move(by: 1, extending: extending) ? selection : nil
        case .moveUp:
            return moveSelection(to: field.previous)
        case .moveDown:
            return moveSelection(to: field.next)
        case .remove:
            removeSelectedRecipients()
        case .copy:
            copySelectedRecipients()
        }
        return .handled
    }

    // MARK: Moving

    /// Whether recipients can go to another field: Zen has only To.
    var canMoveRecipients: Bool {
        !isZen && acceptsEdits
    }

    /// Move recipients to the end of another field. An address that field
    /// already has stays in it once. The moved ones are selected there, and
    /// a Cc or Bcc row left empty closes.
    ///
    /// - Parameters:
    ///   - indexes: Their positions.
    ///   - source: Their field.
    ///   - target: The other field.
    /// - Returns: `true` when they moved.
    @discardableResult
    func moveRecipients(at indexes: Set<Int>, from source: AddressField, to target: AddressField) -> Bool {
        let entries: [String] = RecipientTokens.committed(addresses(source))
        let moved: [String] = indexes.sorted().filter(entries.indices.contains).map { entries[$0] }
        guard canMoveRecipients, source != target, !moved.isEmpty else {
            return false
        }
        let text: String = RecipientTokens.appending(moved, to: addresses(target))
        // Both fields at once: one change to save.
        setFields([source: RecipientTokens.removing(indexes, in: addresses(source)), target: text])
        suggester.dismiss()
        closeRowIfEmpty(source)
        let there: [String] = RecipientTokens.committed(text)
        recipientSelection = RecipientSelection(
            field: target, entries: there, indexes: Set(moved.compactMap { RecipientTokens.position(of: $0, in: there) }))
        return true
    }

    /// Move the selected recipients to a field.
    ///
    /// - Parameter target: The field; `nil` past the first or the last one, where the key does nothing.
    /// - Returns: What the key did.
    private func moveSelection(to target: AddressField?) -> RecipientKeyOutcome {
        guard let selection = currentSelection, let target,
            moveRecipients(at: selection.indexes, from: selection.field, to: target)
        else {
            return .handled
        }
        return .moved(to: target)
    }

    /// Remove the selected recipients.
    private func removeSelectedRecipients() {
        guard let selection = currentSelection else {
            return
        }
        setFields([selection.field: RecipientTokens.removing(selection.indexes, in: addresses(selection.field))])
        recipientSelection = nil
    }

    /// Copy the addresses of the selected recipients.
    private func copySelectedRecipients() {
        guard let selection = currentSelection else {
            return
        }
        copyText(selection.selected.map { AddressList.address(in: $0) ?? $0 }.joined(separator: ", "))
    }

    /// Carry out a line of the recipients' menu for the selected ones.
    ///
    /// - Parameter item: The line.
    /// - Returns: The field the keyboard goes to, when they moved.
    @discardableResult
    func chooseRecipientMenu(_ item: RecipientMenuItem) -> AddressField? {
        switch item {
        case .move(let target):
            return moveSelection(to: target) == .moved(to: target) ? target : nil
        case .copy:
            copySelectedRecipients()
        case .remove:
            removeSelectedRecipients()
        }
        return nil
    }

    // MARK: Dragging

    /// Whether the full editor shows a field's row: To always, Cc and Bcc
    /// when they were opened, and while recipients are dragged.
    ///
    /// - Parameter field: The field.
    /// - Returns: `true` when the row shows.
    func showsRow(_ field: AddressField) -> Bool {
        switch field {
        case .to: return true
        case .cc: return showsCc || recipientDrag != nil
        case .bcc: return showsBcc || recipientDrag != nil
        }
    }

    /// Whether a recipient is being dragged: it stays where it was, faded.
    ///
    /// - Parameters:
    ///   - index: Its position.
    ///   - field: Its field.
    /// - Returns: `true` when the pointer carries it.
    func isCarried(_ index: Int, in field: AddressField) -> Bool {
        recipientDrag.map { $0.carried.field == field && $0.carried.indexes.contains(index) } ?? false
    }

    /// Begin to drag a recipient: with the other selected ones when it is selected, else alone.
    ///
    /// - Parameters:
    ///   - index: Its position.
    ///   - field: Its field.
    ///   - grab: How far the pointer is from its top left corner.
    ///   - point: The pointer in the window, from the top left.
    /// - Returns: `false` when it cannot go anywhere.
    @discardableResult
    func beginRecipientDrag(at index: Int, in field: AddressField, grab: CGSize, point: CGPoint) -> Bool {
        let chips: [RecipientChip] = chips(in: field)
        guard canMoveRecipients, chips.indices.contains(index) else {
            return false
        }
        let selected: Set<Int> = selectedRecipients(in: field)
        let indexes: Set<Int> = selected.contains(index) ? selected : [index]
        suggester.dismiss()
        clearRecipientSelection()
        recipientDrag = RecipientDrag(
            carried: RecipientSelection(field: field, entries: chips.map(\.entry), indexes: indexes),
            chips: ([index] + indexes.subtracting([index]).sorted()).map { chips[$0] }, grab: grab, point: point)
        return true
    }

    /// The pointer moved with the dragged recipients.
    ///
    /// - Parameter point: Where it is.
    func dragRecipients(to point: CGPoint) {
        guard var drag = recipientDrag else {
            return
        }
        drag.point = point
        drag.hit = recipientZones.hit(at: point, from: drag.carried.field, holding: drag.hit)
        recipientDrag = drag
    }

    /// Let go of the dragged recipients: they move to the field under the
    /// pointer, or stay when there is none.
    ///
    /// - Parameter point: Where the pointer is now; the last move it
    ///   reported can be somewhere else.
    /// - Returns: The field they moved to.
    @discardableResult
    func dropRecipients(at point: CGPoint) -> AddressField? {
        dragRecipients(to: point)
        guard let drag = recipientDrag else {
            return nil
        }
        recipientDrag = nil
        let carried: RecipientSelection = drag.carried
        // The list may have changed meanwhile (another mode of the quick reply).
        guard let target = drag.target, carried.entries == RecipientTokens.committed(addresses(carried.field)),
            moveRecipients(at: carried.indexes, from: carried.field, to: target)
        else {
            return nil
        }
        clearRecipientSelection()
        return target
    }

    /// Put the dragged recipients back.
    func cancelRecipientDrag() {
        if recipientDrag != nil {
            recipientDrag = nil
        }
    }

    /// Esc with recipients dragged or selected: puts them back, or selects nothing.
    ///
    /// - Returns: `true` when it did either.
    func escapeRecipients() -> Bool {
        if recipientDrag != nil {
            cancelRecipientDrag()
            return true
        }
        guard hasRecipientSelection else {
            return false
        }
        clearRecipientSelection()
        return true
    }
}
