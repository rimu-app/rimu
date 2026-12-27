import SwiftUI

/// The Figma "Sidebar section header" (143:228) over an account's labels or
/// folders: 24 high, radius 6, padding 0/4, 4 apart; a 12 pt chevron
/// (down when open, right when closed; text/tertiary), the title in Section
/// style (text/tertiary, text/secondary under the pointer, on bg/hover),
/// while closed the number of labels (Caption, text/tertiary), and the place
/// of the + button, which lies on top (`SidebarNewFolderButton`).
/// Clicking anywhere else on it opens or closes the list.
struct SidebarFolderHeader: View {
    /// "Labels" or "Folders".
    let title: String
    /// The number of labels or folders (shown while closed).
    let count: Int
    /// Whether the list is open.
    let isExpanded: Bool
    /// Opens or closes the list.
    let action: () -> Void

    /// Whether the pointer is over the header.
    @State private var hovering: Bool = false

    /// The header as a plain button.
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                IconView(isExpanded ? .chevronDown : .chevronRight, size: Metrics.scaled(12), color: Palette.textTertiary)
                    .frame(width: Metrics.scaled(12), height: Metrics.scaled(12))
                Text(title)
                    .font(Typography.section)
                    .tracking(Typography.sectionTracking)
                    .foregroundStyle(hovering ? Palette.textSecondary : Palette.textTertiary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Metrics.scaled(14))
                if !isExpanded {
                    Text("\(count)")
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .monospacedDigit()
                        .foregroundStyle(Palette.textTertiary)
                        .frame(height: Metrics.scaled(14))
                }
                Color.clear.frame(width: SidebarNewFolderButton.side, height: SidebarNewFolderButton.side)
            }
            .padding(.horizontal, SidebarNewFolderButton.inset)
            .frame(height: Metrics.scaled(24))
            .background(hovering ? Palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(isExpanded ? title : "\(title), \(count)")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .accessibilityAddTraits(.isHeader)
    }
}

/// The + at the right end of the "Labels" or "Folders" header (Figma "Folder
/// levels"): a 14 pt plus (text/tertiary) in a 20x20 button, 4 from the
/// header's end, on bg/hover under the pointer. It makes a new label or
/// folder at the top level. While the account's folders can't be changed it
/// is at 45 % and a click opens the header's menu instead.
struct SidebarNewFolderButton: View {
    /// The button's width and height.
    static var side: CGFloat { Metrics.scaled(20) }
    /// The space between the button and the header's end.
    static let inset: CGFloat = 4

    /// Whether the account has labels (Gmail) rather than folders.
    let isLabel: Bool
    /// Whether the account's folders can be changed now.
    let isAvailable: Bool
    /// Whether the header's menu is open.
    let isMenuOpen: Bool
    /// What a click does, given where a menu under the button goes (window
    /// coordinates, top-left origin).
    let action: (CGPoint) -> Void

    /// Whether the pointer is over the button.
    @State private var hovering: Bool = false
    /// Where the button is in its window.
    @State private var anchor: RowAnchor = RowAnchor()

    /// The button.
    var body: some View {
        let title: String = Self.title(isLabel: isLabel)
        Button {
            action(anchor.belowPoint)
        } label: {
            IconView(.plus, size: Metrics.scaled(14), color: Palette.textTertiary)
                .frame(width: Self.side, height: Self.side)
                .opacity(isAvailable ? 1 : 0.45)
                .background(
                    hovering && isAvailable ? Palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RowAnchorView(anchor: anchor))
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
        .menuOpenerAccessibility(isOpen: isMenuOpen)
        .padding(.trailing, Self.inset)
    }

    /// The tooltip and what VoiceOver reads.
    ///
    /// - Parameter isLabel: Whether the account has labels (Gmail).
    /// - Returns: "New Label" or "New Folder".
    static func title(isLabel: Bool) -> String {
        isLabel ? "New Label" : "New Folder"
    }
}

/// The line under the header of an account without labels or folders (Figma
/// "Folder levels"): Caption, text/tertiary, 24 high, starting where the
/// header's title does.
struct SidebarNoFoldersRow: View {
    /// Whether the account has labels (Gmail) rather than folders.
    let isLabel: Bool

    /// The line.
    var body: some View {
        Text(Self.text(isLabel: isLabel))
            .font(Typography.caption)
            .tracking(Typography.captionTracking)
            .foregroundStyle(Palette.textTertiary)
            .lineLimit(1)
            .padding(.leading, 8 + Metrics.scaled(12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Metrics.scaled(24))
    }

    /// The words.
    ///
    /// - Parameter isLabel: Whether the account has labels (Gmail).
    /// - Returns: "No labels yet" or "No folders yet".
    static func text(isLabel: Bool) -> String {
        isLabel ? "No labels yet" : "No folders yet"
    }
}
