import SwiftUI

/// The Figma "Sidebar item": 28 high, radius 6, padding 5/8, a 16 pt leading
/// slot, 8 pt gap, the label (Regular 13, Medium when selected) and a
/// right-aligned unread count (Caption, hidden at zero).
///
/// A row of the label tree (Figma "Folder levels") starts with a 12 pt arrow
/// 4 pt in (text/tertiary; down when the children show, right when hidden),
/// 4 before the icon, and its label is 10 after the icon; without children
/// the arrow's place stays empty. Clicking the arrow shows or hides the
/// children, clicking the rest of the row selects it.
struct SidebarItem<Leading: View>: View {
    /// The label.
    let title: String
    /// The unread count; hidden at zero.
    let count: UInt32
    /// Whether this row is selected.
    let isSelected: Bool
    /// The tooltip, if any.
    var tooltip: String?
    /// What selecting the row does.
    let action: () -> Void
    /// For a row of the label tree, whether it has children and whether they
    /// show; `nil` for a row outside it, which has no place for an arrow.
    var disclosure: LabelRow.Disclosure?
    /// Shows or hides the children (a click on the arrow).
    var onDisclosure: (() -> Void)?
    /// The 16 pt leading icon or dot.
    @ViewBuilder let leading: () -> Leading

    /// Whether the pointer is over the row.
    @State private var hovering: Bool = false

    /// The row as a plain button.
    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                if isInTree {
                    // The arrow's place; the arrow itself is its own button on top.
                    SidebarArrowPlace()
                }
                leading()
                    .scaleEffect(Metrics.factor)
                    .frame(width: Metrics.scaled(16), height: Metrics.scaled(16))
                    .padding(.trailing, isInTree ? SidebarArrowPlace.titleGap : 8)
                Text(title)
                    .font(isSelected ? Typography.bodyMedium : Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: Metrics.scaled(18))
                Spacer(minLength: isInTree ? 4 : 20)
                if count > 0 {
                    Text("\(count)")
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .monospacedDigit()
                        .foregroundStyle(Palette.faintText(isSelected: isSelected))
                        .frame(height: Metrics.scaled(14))
                }
            }
            .padding(.leading, isInTree ? SidebarArrowPlace.leading : 8)
            .padding(.trailing, 8)
            .padding(.vertical, 5)
            .frame(height: Metrics.scaled(28))
            .background(background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .leading) {
            if let disclosure, hasArrow {
                Button {
                    onDisclosure?()
                } label: {
                    IconView(disclosure.isExpanded ? .chevronDown : .chevronRight, size: Metrics.scaled(12), color: Palette.textTertiary)
                        .frame(width: Metrics.scaled(12), height: Metrics.scaled(12))
                        .padding(4)
                        // A 24 pt target (20 drawn frame + 2 each side).
                        .contentShape(Rectangle().inset(by: -2))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(disclosure.isExpanded ? "Hide \(title)'s labels" : "Show \(title)'s labels")
            }
        }
        .onHover { hovering = $0 }
        .help(tooltip ?? title)
        .accessibilityLabel(count > 0 ? "\(title), \(count) unread" : title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .modifier(DisclosureAccessibility(disclosure: disclosure ?? .none, title: title, onDisclosure: onDisclosure))
    }

    /// Whether the row belongs to the label tree.
    private var isInTree: Bool {
        disclosure != nil
    }

    /// Whether the row starts with an arrow: it has children.
    private var hasArrow: Bool {
        switch disclosure {
        case nil, .some(.none):
            return false
        case .some(.collapsed), .some(.expanded):
            return true
        }
    }

    /// bg/selected when selected, bg/hover under the pointer, else none.
    private var background: Color {
        if isSelected {
            return Palette.selected
        }
        return hovering ? Palette.hover : Color.clear
    }
}

/// The empty place of a label tree row's arrow, 12 wide with 4 after it, and
/// the row's other distances, shared with the name field that replaces a row.
struct SidebarArrowPlace: View {
    /// The space before the arrow.
    static let leading: CGFloat = 4
    /// The space between the icon and the title.
    static let titleGap: CGFloat = 10

    /// The empty place.
    var body: some View {
        Color.clear
            .frame(width: Metrics.scaled(12), height: Metrics.scaled(12))
            .padding(.trailing, 4)
    }
}

/// Puts a row's expand/collapse state on the row itself for VoiceOver, whose
/// row label stands for the chevron button inside it.
private struct DisclosureAccessibility: ViewModifier {
    /// Whether the row has children and whether they show.
    let disclosure: LabelRow.Disclosure
    /// The row's label.
    let title: String
    /// Shows or hides the children.
    let onDisclosure: (() -> Void)?

    /// The row with its value and action.
    ///
    /// - Parameter content: The row.
    /// - Returns: The row, with "Expanded" or "Collapsed" and a named action when it has children.
    func body(content: Content) -> some View {
        switch disclosure {
        case .none:
            content
        case .collapsed:
            content
                .accessibilityValue("Collapsed")
                .accessibilityAction(named: "Show \(title)'s labels") { onDisclosure?() }
        case .expanded:
            content
                .accessibilityValue("Expanded")
                .accessibilityAction(named: "Hide \(title)'s labels") { onDisclosure?() }
        }
    }
}

/// The Figma sidebar section header: Semibold 11/14, tracking 0.3,
/// text/tertiary, padding 14 top (8 for the small "Folders"/"Labels" header
/// inside an account), 4 bottom, 8 left.
struct SidebarSectionHeader: View {
    /// The header text, not uppercased.
    let title: String
    /// The padding above the text.
    var topPadding: CGFloat = 14

    /// The header block.
    var body: some View {
        Text(title)
            .font(Typography.section)
            .tracking(Typography.sectionTracking)
            .foregroundStyle(Palette.textTertiary)
            .frame(height: Metrics.scaled(14))
            .padding(.top, topPadding)
            .padding(.bottom, 4)
            .padding(.leading, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}
