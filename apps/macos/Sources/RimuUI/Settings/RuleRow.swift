import SwiftUI

/// How a rule's row is drawn.
enum RuleRowLook: CaseIterable, Equatable {
    /// In the list; highlighted while the pointer is over it.
    case plain
    /// As under the pointer: its menu is open.
    case highlighted
    /// In the list while another row is dragged: never highlighted.
    case still
    /// The empty row where the dragged rule will land: bg/hover and the divider.
    case gap
    /// Under the pointer while dragged: bg/elevated, a 1 pt border/subtle,
    /// radius 8 and the Popover shadow, without links.
    case lifted
}

/// What a rule's row offers for its place in the order.
struct RuleRowOrder {
    /// The moves it can make.
    let moves: [OrderMove]
    /// Whether its menu is open.
    let isMenuOpen: Bool
    /// Moves the rule one place.
    let onMove: (OrderMove) -> Void
    /// Opens its menu at a point of the window (top-left origin).
    let onShowMenu: (CGPoint) -> Void
}

/// A rule's row (Figma 366:44189, under the pointer 366:44203): 54 high
/// with its 1 pt bottom border/subtle, padding 10/14/10/12, 10 apart; the
/// account icon, the name (Body Medium; text/secondary when the rule is
/// off) 1 over the summary (Caption, text/tertiary), and the toggle. Under
/// the pointer: bg/hover and the links "Edit" and "Remove" (Body Medium,
/// text/accent) before the toggle. `RuleRowLook` has the other looks.
struct RuleRow: View {
    /// The rule with its account's position and summary.
    let row: RuleListRow
    /// How it is drawn.
    let look: RuleRowLook
    /// Switches the rule on or off.
    let onToggle: (Bool) -> Void
    /// Opens the editor on the rule.
    let onEdit: () -> Void
    /// Removes the rule.
    let onRemove: () -> Void
    /// Its place in the order, for VoiceOver; `nil` for the dragged copy.
    var order: RuleRowOrder? = nil

    /// Whether the pointer is over the row.
    @State private var hovering: Bool = false

    /// The row on its background.
    var body: some View {
        content
            .opacity(look == .gap ? 0 : 1)
            .background(background)
            .overlay(alignment: .bottom) {
                if look != .lifted {
                    Rectangle().fill(Palette.borderSubtle).frame(height: 1)
                }
            }
            .modifier(RuleRowLift(isLifted: look == .lifted))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(count: 2, perform: onEdit)
    }

    /// Whether the row shows as under the pointer.
    private var isHighlighted: Bool {
        switch look {
        case .plain: return hovering
        case .highlighted: return true
        case .still, .gap, .lifted: return false
        }
    }

    /// The row's fill; the lifted row has its own.
    private var background: Color {
        isHighlighted || look == .gap ? Palette.hover : Color.clear
    }

    /// The icon, the texts, the links and the toggle.
    private var content: some View {
        HStack(spacing: 10) {
            if let index = row.accountIndex {
                AccountIconView(index: index)
            } else {
                Color.clear.frame(width: 16, height: 16)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(row.rule.name)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(row.rule.enabled ? Palette.textPrimary : Palette.textSecondary)
                    .frame(height: Metrics.scaled(18))
                Text(row.summary)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: Metrics.scaled(14))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if isHighlighted {
                link("Edit", action: onEdit)
                link("Remove", action: onRemove)
            }
            RimuToggle(isOn: Binding(get: { row.rule.enabled }, set: { onToggle($0) }), label: row.rule.name)
                .modifier(RuleOrderAccessibility(order: order))
        }
        .padding(.top, 10)
        .padding(.bottom, 11)
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(height: Metrics.scaled(54))
    }

    /// A text link of the row.
    ///
    /// - Parameters:
    ///   - title: "Edit" or "Remove".
    ///   - action: What it does.
    /// - Returns: The link.
    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Typography.bodyMedium)
                .foregroundStyle(Palette.textAccent)
                .frame(height: Metrics.scaled(18))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) \(row.rule.name)")
    }
}

/// The card a dragged row is drawn on.
private struct RuleRowLift: ViewModifier {
    /// Whether the row is lifted.
    let isLifted: Bool

    /// The row, on its card while lifted.
    ///
    /// - Parameter content: The row.
    /// - Returns: The row.
    @ViewBuilder
    func body(content: Content) -> some View {
        if isLifted {
            content
                .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1)
                )
                // One layer, so the shadow falls around the card only.
                .compositingGroup()
                .popoverShadow()
        } else {
            content
        }
    }
}

/// Gives a rule's toggle, the element VoiceOver lands on in its row, the
/// actions "Move Up" and "Move Down" and Show Menu. Focus comes back to it
/// when the menu closes.
private struct RuleOrderAccessibility: ViewModifier {
    /// The rule's place in the order; `nil` adds nothing.
    let order: RuleRowOrder?
    /// Where the toggle is in its window, for the menu.
    @State private var anchor: RowAnchor = RowAnchor()

    /// The toggle with its actions.
    ///
    /// - Parameter content: The toggle.
    /// - Returns: The toggle.
    @ViewBuilder
    func body(content: Content) -> some View {
        if let order {
            content
                .background(RowAnchorView(anchor: anchor))
                .accessibilityActions {
                    ForEach(order.moves, id: \.self) { move in
                        Button(move.title) { order.onMove(move) }
                    }
                }
                .accessibilityAction(.showMenu) { order.onShowMenu(anchor.menuPoint) }
                .menuOpenerAccessibility(isOpen: order.isMenuOpen)
        } else {
            content
        }
    }
}
