import SwiftUI

/// The Figma "Sidebar item": 28 high, radius 6, padding 5/8, a 16 pt leading
/// slot, 8 pt gap, the label (Regular 13, Medium when selected) and a
/// right-aligned unread count (Caption, hidden at zero). With "Has
/// children", a 12 pt chevron (text/tertiary; down when the children show,
/// right when hidden) ends the row, right of the count; clicking it shows or
/// hides the children, clicking the rest of the row selects it.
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
    /// Whether the row has children and whether they show (no chevron without children).
    var disclosure: LabelRow.Disclosure = .none
    /// Shows or hides the children (a click on the chevron).
    var onDisclosure: (() -> Void)?
    /// The 16 pt leading icon or dot.
    @ViewBuilder let leading: () -> Leading

    /// Whether the pointer is over the row.
    @State private var hovering: Bool = false

    /// The row as a plain button.
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                leading()
                    .scaleEffect(Metrics.factor)
                    .frame(width: Metrics.scaled(16), height: Metrics.scaled(16))
                Text(title)
                    .font(isSelected ? Typography.bodyMedium : Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: Metrics.scaled(18))
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)")
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .monospacedDigit()
                        .foregroundStyle(Palette.faintText(isSelected: isSelected))
                        .frame(height: Metrics.scaled(14))
                }
                if hasChevron {
                    // The chevron's place; the chevron itself is its own button on top.
                    Color.clear.frame(width: 12, height: 12)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(height: Metrics.scaled(28))
            .background(background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if hasChevron {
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
                .padding(.trailing, 4)
                .accessibilityLabel(disclosure.isExpanded ? "Hide \(title)'s labels" : "Show \(title)'s labels")
            }
        }
        .onHover { hovering = $0 }
        .help(tooltip ?? title)
        .accessibilityLabel(count > 0 ? "\(title), \(count) unread" : title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .modifier(DisclosureAccessibility(disclosure: disclosure, title: title, onDisclosure: onDisclosure))
    }

    /// Whether the row ends with a chevron ("Has children").
    private var hasChevron: Bool {
        switch disclosure {
        case .none:
            return false
        case .collapsed, .expanded:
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
