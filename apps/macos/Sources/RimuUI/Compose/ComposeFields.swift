import RimuCore
import SwiftUI

/// The Figma compose "Fields": padding 20 at the sides; rows 8 pt top and
/// bottom with a bottom hairline, a 56 pt tertiary label and 10 pt gap.
/// From (account icon, "Name <address>", chevron), To (recipient chips and
/// the text being typed, with Cc and Bcc toggles at right), optional Cc and
/// Bcc rows, Subject. In a window too low for them all, the rows of addresses
/// scroll between From and Subject (`FittingScrollView`): the line being typed
/// stays in view, and dragged recipients scroll them (`RecipientScroll`).
struct ComposeFields: View {
    /// The draft.
    let model: ComposeModel
    /// The window's field focus.
    var focus: FocusState<ComposeFieldFocus?>.Binding

    /// The padding at the sides of the rows.
    private static let sidePadding: CGFloat = 20

    /// The rows.
    var body: some View {
        VStack(spacing: 0) {
            fromRow
                .padding(.horizontal, Self.sidePadding)
            FittingScrollView {
                VStack(spacing: 0) {
                    RecipientRow(model: model, field: .to, label: "To", focus: focus)
                    if model.showsRow(.cc) {
                        RecipientRow(model: model, field: .cc, label: "Cc", focus: focus)
                    }
                    if model.showsRow(.bcc) {
                        RecipientRow(model: model, field: .bcc, label: "Bcc", focus: focus)
                    }
                }
                // Inside, so that the scroll bar is beside the rows.
                .padding(.horizontal, Self.sidePadding)
                .background(RecipientDragScroll(model: model, isDragging: model.recipientDrag != nil))
            }
            ComposeRow(label: "Subject", verticalPadding: 8) {
                TextField("", text: subjectBinding)
                    .textFieldStyle(.plain)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .focused(focus, equals: .subject)
                    .accessibilityLabel("Subject")
            }
            .padding(.horizontal, Self.sidePadding)
        }
        .recipientDragging(model, radius: RecipientPill.radius) { RecipientPill(chip: $0, isLifted: true) }
    }

    /// From: the account's icon, "Name <address>" (the sending address with
    /// its own display name) and a chevron; clicking opens the From menu.
    /// With only one address in all there is no chevron and no menu. A
    /// draft that will be signed has the signed mark 10 after them, and one
    /// that can be encrypted the lock 10 after that (`EncryptionLockButton`).
    /// These always show in full: a sender too long for the row is shortened
    /// in its middle, and its tooltip and VoiceOver have all of it.
    private var fromRow: some View {
        let sender: String? = model.currentFrom.map(SenderAddresses.fromText)
        return ComposeRow(label: "From", verticalPadding: 8) {
            HStack(spacing: 10) {
                Button {
                    if model.fromMenu == nil {
                        model.openFromMenu()
                    } else {
                        model.closeFromMenu()
                    }
                } label: {
                    HStack(spacing: 10) {
                        if model.accounts.contains(where: { $0.id == model.draft.accountID }) {
                            AccountIconView(accountID: model.draft.accountID)
                        }
                        Text(sender ?? "Choose an account")
                            .font(Typography.body)
                            .foregroundStyle(Palette.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(height: Metrics.scaled(18))
                        if model.canChooseFrom {
                            IconView(.chevronDown, size: Metrics.scaled(14), color: Palette.textTertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: false, vertical: true)
                .disabled(!model.canChooseFrom)
                .help(sender ?? "")
                .accessibilityLabel("From")
                .accessibilityValue(sender ?? "")
                .menuOpenerAccessibility(isOpen: model.fromMenu != nil)
                if model.showsSignedMark {
                    SignedMark(size: 14)
                }
                EncryptionLockButton(model: model, size: 14, popoverEdge: .leading) {
                    Task { await model.toggleEncryption() }
                }
            }
        }
    }

    /// The subject.
    private var subjectBinding: Binding<String> {
        Binding(get: { model.draft.subject }, set: { model.setSubject($0) })
    }
}

/// One labelled compose row with its bottom hairline.
struct ComposeRow<Content: View>: View {
    /// The label (56 pt, Body, text/tertiary).
    let label: String
    /// Vertical padding (8 in Figma; the To row is 10 around its chips).
    let verticalPadding: CGFloat
    /// The field.
    @ViewBuilder let content: () -> Content

    /// Label, field and hairline.
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(label)
                .font(Typography.body)
                .foregroundStyle(Palette.textTertiary)
                .frame(width: Metrics.scaled(56), height: Metrics.scaled(18), alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .padding(.vertical, verticalPadding)
        .frame(minHeight: Metrics.scaled(35))
        .background(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
    }
}

/// An address row: the address field (`RecipientField`) and (on To) the Cc
/// and Bcc toggles. While recipients are dragged every row is at least as
/// high as one with a recipient, and the one they would drop in is outlined.
struct RecipientRow: View {
    /// The draft.
    let model: ComposeModel
    /// Which field.
    let field: AddressField
    /// Its label.
    let label: String
    /// The window's field focus.
    var focus: FocusState<ComposeFieldFocus?>.Binding

    /// Label, address field, toggles.
    var body: some View {
        ComposeRow(label: label, verticalPadding: 8) {
            RecipientField(model: model, field: field, label: label, focus: focus)
                .frame(minHeight: model.recipientDrag == nil ? nil : RecipientPill.height)
            if field == .to {
                toggles
            }
        }
        .overlay(alignment: .bottomTrailing) {
            let invalid: [String] = model.invalidEntries(in: field)
            if !invalid.isEmpty {
                Text("Not an address: \(invalid.joined(separator: ", "))")
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.danger)
                    .padding(.bottom, 2)
            }
        }
        .overlay {
            if model.recipientDrag?.target == field {
                // From 6 before the recipients to the end of the row.
                RecipientDropOutline()
                    .padding(.leading, Metrics.scaled(56) + 4)
                    .padding(.vertical, 3)
            }
        }
        .recipientZone(.row(field), of: model)
    }

    /// "Cc" and "Bcc" (Body, text/tertiary) that reveal their rows.
    private var toggles: some View {
        HStack(spacing: 10) {
            if !model.showsRow(.cc) {
                Button("Cc") {
                    model.reveal(.cc)
                    focus.wrappedValue = .cc
                }
            }
            if !model.showsRow(.bcc) {
                Button("Bcc") {
                    model.reveal(.bcc)
                    focus.wrappedValue = .bcc
                }
            }
        }
        .buttonStyle(.plain)
        .font(Typography.body)
        .foregroundStyle(Palette.textTertiary)
    }
}

/// An address field: chips for finished recipients, a plain field for the one
/// being typed (Return, Tab, a comma and leaving the field finish a valid
/// address: `ComposeModel.handle(_:typingIn:)`, `leaveAddressField`; the
/// chips can be selected and moved: `RecipientInteraction`), and the
/// "Recipient suggestions" popover under that field (in a child window, so a
/// small window does not cut it off).
struct RecipientField: View {
    /// The draft.
    let model: ComposeModel
    /// Which field.
    let field: AddressField
    /// What VoiceOver calls it.
    let label: String
    /// The window's field focus.
    var focus: FocusState<ComposeFieldFocus?>.Binding

    /// Chips and input; the suggestions hang under the input.
    var body: some View {
        ChipFlow(spacing: 6) {
            ForEach(Array(model.chips(in: field).enumerated()), id: \.offset) { index, chip in
                RecipientChipView(chip: chip, index: index, field: field, interaction: interaction) {
                    model.removeChip(at: index, in: field)
                }
                .scrolledIntoView(while: selectionEnd == index, after: index, margin: 8)
            }
            TextField("", text: typingBinding)
                .textFieldStyle(.plain)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .frame(minWidth: 120)
                .focused(focus, equals: ComposeFieldFocus(field))
                .onSubmit { model.commitTyping(in: field) }
                .background(
                    RecipientSuggestionsAnchor(
                        suggester: model.suggester,
                        isShowing: model.suggester.field == field && model.suggester.isShowing,
                        rowCount: model.suggester.suggestions.count
                    ) { index in
                        model.suggester.highlight(index)
                        _ = model.acceptSuggestion()
                    }
                )
                .scrolledIntoView(
                    while: focus.wrappedValue == ComposeFieldFocus(field) && !model.hasRecipientSelection,
                    after: model.addresses(field), margin: 10)
                .accessibilityLabel(label)
        }
    }

    /// The recipient at the end of the selection that the arrows move, when it is in this field.
    private var selectionEnd: Int? {
        model.currentSelection.flatMap { $0.field == field ? $0.lead : nil }
    }

    /// How the recipients act: a field takes the keyboard with the window's
    /// focus, also when the one that had it closed after a drop.
    private var interaction: RecipientInteraction {
        RecipientInteraction(
            model: model,
            takeKeyboard: { focus.wrappedValue = ComposeFieldFocus($0) },
            beginDrag: { model.beginRecipientDrag(at: $0, in: $1, grab: $2, point: $3) },
            dropped: { source, target in
                if !model.showsRow(source), focus.wrappedValue == ComposeFieldFocus(source) {
                    focus.wrappedValue = ComposeFieldFocus(target)
                }
            })
    }

    /// The text being typed; a separator in it finishes the entry.
    private var typingBinding: Binding<String> {
        Binding(get: { model.typing(in: field) }, set: { model.setTyping($0, in: field) })
    }
}

/// Lays chips and the input out left to right, wrapping onto new lines. The
/// input is less tall than a chip, and each line's items are centred on it, so
/// typed text is level with the names in the chips.
struct ChipFlow: Layout {
    /// Gap between items and lines.
    let spacing: CGFloat

    /// The size needed for the proposed width.
    ///
    /// - Parameters:
    ///   - proposal: The proposed size.
    ///   - subviews: The items.
    ///   - cache: Unused.
    /// - Returns: The size.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width: CGFloat = proposal.width ?? 600
        return arrange(subviews: subviews, width: width).size
    }

    /// Place the items.
    ///
    /// - Parameters:
    ///   - bounds: The area.
    ///   - proposal: The proposed size.
    ///   - subviews: The items.
    ///   - cache: Unused.
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout: (size: CGSize, frames: [CGRect]) = arrange(subviews: subviews, width: bounds.width)
        for (subview, frame) in zip(subviews, layout.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    /// Compute frames: items in rows (`RecipientsFlow`); the last item (the
    /// input) fills the rest of its row.
    ///
    /// - Parameters:
    ///   - subviews: The items.
    ///   - width: The available width.
    /// - Returns: The total size and each item's frame.
    private func arrange(subviews: Subviews, width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        let arrangement: RecipientsFlow.Arrangement = RecipientsFlow.arrange(
            sizes: subviews.map { $0.sizeThatFits(.unspecified) }, trailing: nil, width: width, spacing: spacing,
            lineSpacing: spacing)
        var frames: [CGRect] = arrangement.frames
        if let input = frames.popLast() {
            frames.append(CGRect(x: input.minX, y: input.minY, width: max(input.width, width - input.minX), height: input.height))
        }
        return (arrangement.size, frames)
    }
}

/// Which compose field has the keyboard (the body is an AppKit view and not listed).
enum ComposeFieldFocus: Hashable {
    /// `To`.
    case to
    /// `Cc`.
    case cc
    /// `Bcc`.
    case bcc
    /// The subject.
    case subject

    /// The focus value for an address field.
    ///
    /// - Parameter field: The field.
    init(_ field: AddressField) {
        switch field {
        case .to:
            self = .to
        case .cc:
            self = .cc
        case .bcc:
            self = .bcc
        }
    }

    /// The address field this focus value stands for; `nil` for the subject.
    var addressField: AddressField? {
        switch self {
        case .to:
            return .to
        case .cc:
            return .cc
        case .bcc:
            return .bcc
        case .subject:
            return nil
        }
    }
}
