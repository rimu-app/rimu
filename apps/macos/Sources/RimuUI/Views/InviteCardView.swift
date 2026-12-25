import SwiftUI

/// The invitation card of an expanded message (Figma "33 · Calendar
/// invites"), between the sender row (and its note) and the body: bg/window,
/// radius 8, no stroke, padding 12/14, lines 6 apart, leading-aligned. In
/// order: the first line of an updated or cancelled event (Regular 12/22,
/// text/tertiary), the title (Headline, 18 high), the date line, the repeat
/// line and the location (Regular 13/22, text/primary; the location on one
/// truncated line), the guests (Regular 12/22, text/tertiary, one line
/// truncated at the end), then the actions 6 further down: Accept, Maybe and
/// Decline as push buttons and "Add to Calendar" for an unanswered or
/// updated event; the answer, "Change" and "Add to Calendar" for an answered
/// one; "Add to Calendar" alone for one that cannot be answered; nothing
/// for a cancelled one. VoiceOver reads it as the group "Invitation".
struct InviteCardView: View {
    /// What the card shows.
    let card: InviteCard
    /// Whether the "Change" menu is open.
    let isMenuOpen: Bool
    /// An answer was chosen (a button or a menu row).
    let onAnswer: @MainActor (InviteAnswer) -> Void
    /// "Add to Calendar" was clicked.
    let onAddToCalendar: @MainActor () -> Void
    /// Opens or closes the "Change" menu.
    let onToggleMenu: @MainActor () -> Void
    /// Closes the "Change" menu.
    let onCloseMenu: @MainActor () -> Void

    /// The "Change" link's frame (global), where a click is not "outside" its menu.
    @State private var changeFrame: CGRect = .zero

    /// The card.
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let first = InviteText.firstLine(card.state, organizer: card.organizerName) {
                line(first, font: Typography.callout, color: Palette.textTertiary)
            }
            if !card.title.isEmpty {
                Text(card.title)
                    .font(Typography.headline)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(18))
            }
            line(InviteText.when(start: card.start, end: card.end), font: Typography.body, color: Palette.textPrimary)
            if let repeatLine = card.repeatLine {
                line(repeatLine, font: Typography.body, color: Palette.textPrimary)
            }
            if let location = card.location {
                line(location, font: Typography.body, color: Palette.textPrimary)
            }
            if let guests = InviteText.guests(organizer: card.organizerName, guests: card.guestNames, youAreGuest: card.youAreGuest) {
                line(guests, font: Typography.callout, color: Palette.textTertiary)
            }
            actions
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.window, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(InviteText.cardLabel)
    }

    /// One line of text on a 22 pt line, truncated at its end.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - font: The text style.
    ///   - color: The colour.
    /// - Returns: The line.
    private func line(_ text: String, font: Font, color: Color) -> some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(height: Metrics.scaled(22))
    }

    /// The actions row for the card's state, 6 below the lines (none for a cancelled event).
    @ViewBuilder private var actions: some View {
        switch card.state {
        case .unanswered, .updated:
            row {
                ForEach(InviteAnswer.allCases, id: \.self) { answer in
                    SettingsButton(title: InviteText.button(answer)) { onAnswer(answer) }
                }
                InviteLink(title: InviteText.addToCalendar, action: onAddToCalendar)
            }
        case .answered(let answer):
            row {
                Text(InviteText.answered(answer))
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(22))
                changeLink
                InviteLink(title: InviteText.addToCalendar, action: onAddToCalendar)
            }
        case .readOnly:
            row {
                InviteLink(title: InviteText.addToCalendar, action: onAddToCalendar)
            }
        case .cancelled:
            EmptyView()
        }
    }

    /// The actions in a row 8 apart, centred, 6 below the lines. Each keeps
    /// its whole title: what does not fit goes on a line below.
    ///
    /// - Parameter content: The row's items.
    /// - Returns: The row.
    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        WrapLayout(spacing: 8, lineSpacing: 8) {
            content()
        }
        .padding(.top, 6)
    }

    /// "Change" and, while open, its menu 4 below it, left edges aligned.
    private var changeLink: some View {
        InviteLink(title: InviteText.change, action: onToggleMenu)
            .menuOpenerAccessibility(isOpen: isMenuOpen)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { changeFrame = $0 }
            .overlay(alignment: .topLeading) {
                if isMenuOpen {
                    InviteChangeMenu(anchor: changeFrame, onClose: onCloseMenu) { answer in
                        onCloseMenu()
                        onAnswer(answer)
                    }
                    .fixedSize()
                    .offset(y: changeFrame.height + 4)
                }
            }
    }
}

/// A link of the invitation card ("Add to Calendar", "Change"): its title
/// in Body Medium, text/accent, as a plain text button like the undo bar's
/// "Undo".
struct InviteLink: View {
    /// The title.
    let title: String
    /// What a click does.
    let action: @MainActor () -> Void

    /// The link.
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Typography.bodyMedium)
                .foregroundStyle(Palette.textAccent)
                .lineLimit(1)
                .fixedSize()
                .frame(height: Metrics.scaled(18))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
