import RimuCore
import SwiftUI

/// The Figma compose "Fields": padding 20 at the sides; rows 8 pt top and
/// bottom with a bottom hairline, a 56 pt tertiary label and 10 pt gap.
/// From (account icon, "Name <address>", chevron), To (recipient chips and
/// the text being typed, with Cc and Bcc toggles at right), optional Cc and
/// Bcc rows, Subject.
struct ComposeFields: View {
    /// The draft.
    let model: ComposeModel
    /// The window's field focus.
    var focus: FocusState<ComposeFieldFocus?>.Binding

    /// The rows.
    var body: some View {
        VStack(spacing: 0) {
            fromRow
            RecipientRow(model: model, field: .to, label: "To", focus: focus)
            if model.showsCc {
                RecipientRow(model: model, field: .cc, label: "Cc", focus: focus)
            }
            if model.showsBcc {
                RecipientRow(model: model, field: .bcc, label: "Bcc", focus: focus)
            }
            ComposeRow(label: "Subject", verticalPadding: 8) {
                TextField("", text: subjectBinding)
                    .textFieldStyle(.plain)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .focused(focus, equals: .subject)
                    .accessibilityLabel("Subject")
            }
        }
        .padding(.horizontal, 20)
    }

    /// From: the account's icon, "Name <address>" (the sending address with
    /// its own display name) and a chevron; clicking opens the From menu.
    /// With only one address in all there is no chevron and no menu. A
    /// draft that will be signed has the signed mark 10 after them.
    private var fromRow: some View {
        ComposeRow(label: "From", verticalPadding: 8) {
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
                        Text(model.currentFrom.map(SenderAddresses.fromText) ?? "Choose an account")
                            .font(Typography.body)
                            .foregroundStyle(Palette.textPrimary)
                            .frame(height: Metrics.scaled(18))
                        if model.canChooseFrom {
                            IconView(.chevronDown, size: Metrics.scaled(14), color: Palette.textTertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .disabled(!model.canChooseFrom)
                .accessibilityLabel("From")
                .menuOpenerAccessibility(isOpen: model.fromMenu != nil)
                if model.signing != nil {
                    SignedMark(size: 14)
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
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
    }
}

/// An address row: the address field (`RecipientField`) and (on To) the Cc
/// and Bcc toggles.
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
    }

    /// "Cc" and "Bcc" (Body, text/tertiary) that reveal their rows.
    private var toggles: some View {
        HStack(spacing: 10) {
            if !model.showsCc {
                Button("Cc") {
                    model.reveal(.cc)
                    focus.wrappedValue = .cc
                }
            }
            if !model.showsBcc {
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
/// address: `ComposeModel.handle(_:typingIn:)`, `leaveAddressField`), and the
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
                RecipientChipView(chip: chip) {
                    model.removeChip(at: index, in: field)
                }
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
                .accessibilityLabel(label)
        }
    }

    /// The text being typed; a separator in it finishes the entry.
    private var typingBinding: Binding<String> {
        Binding(get: { model.typing(in: field) }, set: { model.setTyping($0, in: field) })
    }
}

/// The Figma "Recipient" chip: radius 12, bg/inset, padding 2/8/2/4, an 18 pt
/// initials avatar and the name (Body). Invalid entries are drawn in danger.
struct RecipientChipView: View {
    /// The chip.
    let chip: RecipientChip
    /// Removes the chip.
    let onRemove: () -> Void
    /// Whether the pointer is over the chip (shows the remove button).
    @State private var hovering: Bool = false

    /// Avatar, label, and a remove button on hover.
    var body: some View {
        HStack(spacing: 6) {
            Text(MessageFromRow.initials(of: chip.label))
                .font(.system(size: Typography.size(6.2), weight: .medium))
                .foregroundStyle(Palette.textSecondary)
                .frame(width: Metrics.scaled(18), height: Metrics.scaled(18))
                .background(Palette.inset, in: Circle())
            Text(chip.label)
                .font(Typography.body)
                .foregroundStyle(chip.isValid ? Palette.textPrimary : Palette.danger)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            if hovering {
                Button(action: onRemove) {
                    IconView(.x, size: Metrics.scaled(10), color: Palette.textTertiary)
                        // A 22 pt target (not 24: the chip is 22 high); the layout frame stays 10 pt.
                        .contentShape(Rectangle().inset(by: -6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(chip.label)")
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 2)
        .padding(.leading, 4)
        .padding(.trailing, 8)
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hovering = $0 }
        .help(chip.entry)
        // The remove button shows only on hover; VoiceOver gets the same action.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(for: chip))
        .accessibilityAction(named: "Remove", onRemove)
    }

    /// What VoiceOver reads for a chip.
    ///
    /// - Parameter chip: The chip.
    /// - Returns: Its label; for an invalid entry the label and ", invalid address".
    static func accessibilityLabel(for chip: RecipientChip) -> String {
        chip.isValid ? chip.label : "\(chip.label), invalid address"
    }
}

/// Lays chips and the input out left to right, wrapping onto new lines.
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

    /// Compute frames: items in rows; the last item (the input) fills the rest of its row.
    ///
    /// - Parameters:
    ///   - subviews: The items.
    ///   - width: The available width.
    /// - Returns: The total size and each item's frame.
    private func arrange(subviews: Subviews, width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            var size: CGSize = subview.sizeThatFits(.unspecified)
            let isLast: Bool = index == subviews.count - 1
            if x > 0 && x + size.width > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            if isLast {
                size.width = max(size.width, width - x)
            }
            frames.append(CGRect(x: x, y: y, width: min(size.width, width), height: size.height))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return (CGSize(width: width, height: y + lineHeight), frames)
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
