import SwiftUI

/// The compose From menu (Figma 147:14688): a 400 pt popover under the From
/// line, left-aligned with the account icon; radius 10, bg/elevated, a 1 pt
/// border/subtle, the Popover shadow, padding 6. Each account has a header
/// (its dot and name in Section style, text/tertiary, padding 8/0/4/10, 6
/// apart) over one row per address (padding 7/10/7/12, 8 apart, radius 8):
/// the address (Body), the display name (Caption, text/tertiary, filling)
/// and a 14 pt check (text/accent) on the current one. The highlighted row
/// (pointer or keyboard) has bg/hover.
struct FromMenuView: View {
    /// The draft.
    let model: ComposeModel
    /// The menu.
    let menu: FromMenu
    /// Chooses an address (account id, address); `nil` lets the draft choose it.
    var onChoose: (@MainActor (Int64, String) -> Void)?

    /// Create the menu.
    ///
    /// - Parameters:
    ///   - model: The draft.
    ///   - menu: The menu.
    ///   - onChoose: Chooses an address instead of the draft (a quick reply
    ///     also swaps the signature in its tail); `nil` for the draft's own choice.
    init(model: ComposeModel, menu: FromMenu, onChoose: (@MainActor (Int64, String) -> Void)? = nil) {
        self.model = model
        self.menu = menu
        self.onChoose = onChoose
    }

    /// The popover.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(menu.sections) { section in
                HStack(spacing: 6) {
                    AccountIconView(index: section.index)
                    Text(section.name.uppercased())
                        .accessibilityLabel(section.name)
                        .accessibilityAddTraits(.isHeader)
                        .font(Typography.section)
                        .tracking(Typography.sectionTracking)
                        .foregroundStyle(Palette.textTertiary)
                        .lineLimit(1)
                        .frame(height: Metrics.scaled(14))
                }
                .padding(.top, 8)
                .padding(.bottom, 4)
                .padding(.leading, 10)
                ForEach(section.items) { item in
                    row(item)
                }
            }
        }
        .padding(6)
        .frame(width: Metrics.scaled(400), alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .popoverShadow()
        .menuAccessibility(label: "From")
    }

    /// One address row.
    ///
    /// - Parameter item: The row.
    /// - Returns: The row as a button.
    private func row(_ item: FromMenuItem) -> some View {
        Button {
            if let onChoose {
                onChoose(item.accountID, item.email)
            } else {
                model.chooseFrom(accountID: item.accountID, email: item.email)
            }
        } label: {
            HStack(spacing: 8) {
                Text(item.email)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(18))
                Text(item.displayName)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if item.isCurrent {
                    IconView(.check, size: Metrics.scaled(14), color: Palette.textAccent)
                        .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
                }
            }
            .padding(.vertical, 7)
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .frame(height: Metrics.scaled(32))
            .background(
                menu.highlighted == item ? Palette.hover : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                model.highlightFrom(item)
            }
        }
        .menuItemAccessibility(
            title: MenuAccessibility.spokenTitle(item.email, trailing: item.displayName), selected: menu.highlighted == item,
            checked: item.isCurrent, focusOnOpen: item == (menu.highlighted ?? menu.sections.first?.items.first))
    }
}
