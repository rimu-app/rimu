import ShideCore
import SwiftUI

/// The Figma compose "Fields": padding 20 at the sides; rows 8 pt top and
/// bottom with a bottom hairline, a 56 pt tertiary label and 10 pt gap.
/// From (account dot, "Name <address>", chevron), To (recipient chips and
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
                .zIndex(model.suggester.field == .to ? 1 : 0)
            if model.showsCc {
                RecipientRow(model: model, field: .cc, label: "Cc", focus: focus)
                    .zIndex(model.suggester.field == .cc ? 1 : 0)
            }
            if model.showsBcc {
                RecipientRow(model: model, field: .bcc, label: "Bcc", focus: focus)
                    .zIndex(model.suggester.field == .bcc ? 1 : 0)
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

    /// From: the account's dot, "Name <address>" and a chevron opening the account menu.
    private var fromRow: some View {
        ComposeRow(label: "From", verticalPadding: 8) {
            Menu {
                ForEach(Array(model.accounts.enumerated()), id: \.element.id) { index, account in
                    Button(Self.fromText(account)) { model.setAccount(account.id) }
                        .disabled(account.id == model.draft.accountID)
                }
            } label: {
                HStack(spacing: 10) {
                    if let index = model.accounts.firstIndex(where: { $0.id == model.draft.accountID }) {
                        AccountDot(index: index)
                    }
                    Text(model.account.map(Self.fromText) ?? "Choose an account")
                        .font(Typography.body)
                        .foregroundStyle(Palette.textPrimary)
                        .frame(height: 18)
                    if model.accounts.count > 1 {
                        IconView(.chevronDown, size: 14, color: Palette.textTertiary)
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(model.accounts.count < 2)
            .help(model.accounts.count < 2 ? "The only account" : "Choose the account to send from")
        }
    }

    /// "Name <address>", or the address alone.
    ///
    /// - Parameter account: The account.
    /// - Returns: The text.
    static func fromText(_ account: AccountInfo) -> String {
        account.displayName.isEmpty ? account.email : "\(account.displayName) <\(account.email)>"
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
                .frame(width: 56, height: 18, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .padding(.vertical, verticalPadding)
        .frame(minHeight: 35)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
    }
}

/// An address row: chips for finished recipients, a plain field for the one
/// being typed, the suggestion list under it, and (on To) the Cc and Bcc toggles.
struct RecipientRow: View {
    /// The draft.
    let model: ComposeModel
    /// Which field.
    let field: AddressField
    /// Its label.
    let label: String
    /// The window's field focus.
    var focus: FocusState<ComposeFieldFocus?>.Binding

    /// Label, chips, input, toggles; the suggestion list hangs below.
    var body: some View {
        ComposeRow(label: label, verticalPadding: 8) {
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
                    .onSubmit { _ = model.acceptSuggestion() }
                    .accessibilityLabel(label)
            }
            if field == .to {
                toggles
            }
        }
        .overlay(alignment: .bottomLeading) {
            if model.suggester.field == field && model.suggester.isShowing {
                SuggestionList(suggester: model.suggester) { index in
                    model.suggester.highlight(index)
                    _ = model.acceptSuggestion()
                }
                .offset(x: 66, y: 4)
                .alignmentGuide(.bottom) { $0[.top] }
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
                .font(.system(size: 6.2, weight: .medium))
                .foregroundStyle(Palette.textSecondary)
                .frame(width: 18, height: 18)
                .background(Palette.inset, in: Circle())
            Text(chip.label)
                .font(Typography.body)
                .foregroundStyle(chip.isValid ? Palette.textPrimary : Palette.danger)
                .lineLimit(1)
                .frame(height: 18)
            if hovering {
                Button(action: onRemove) {
                    IconView(.x, size: 10, color: Palette.textTertiary)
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
    }
}

/// The recipient suggestions, styled like the Figma "Palette row" (radius 8,
/// padding 8/12, gap 10, bg/selected for the highlighted row) in an elevated card.
struct SuggestionList: View {
    /// The suggestions.
    let suggester: RecipientSuggester
    /// Accepts the suggestion at a position.
    let onPick: (Int) -> Void

    /// The rows.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(suggester.suggestions.enumerated()), id: \.offset) { index, person in
                Button {
                    onPick(index)
                } label: {
                    HStack(spacing: 10) {
                        IconView(.user, color: Palette.textTertiary)
                        Text(PeopleLine.name(of: person))
                            .font(Typography.body)
                            .foregroundStyle(Palette.textPrimary)
                            .lineLimit(1)
                        if person.name?.isEmpty == false {
                            Text(person.email)
                                .font(Typography.caption)
                                .tracking(Typography.captionTracking)
                                .foregroundStyle(Palette.textTertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .background(
                        index == suggester.highlighted ? Palette.selected : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { suggester.highlight(index) }
                }
                .accessibilityAddTraits(index == suggester.highlighted ? [.isSelected] : [])
            }
        }
        .padding(4)
        .frame(width: 360, alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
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
}
