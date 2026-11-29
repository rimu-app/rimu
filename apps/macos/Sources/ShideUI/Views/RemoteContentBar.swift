import SwiftUI

/// The Figma "Remote content note" (78:196) inside an expanded message,
/// between the From row and the body: 40 high, bg/window, radius 8, padding
/// 6/6/6/12, 4 apart, centred. A 14 pt icon (shield, or a check in
/// status/success once always loaded), a 4 pt gap, the summary (Callout,
/// text/secondary, filling), then the links as ghost buttons.
struct RemoteContentBar: View {
    /// What the note says and offers.
    let note: RemoteContentNote
    /// Called with the link the user chose.
    let onAction: (RemoteContentAction) -> Void

    /// The note.
    var body: some View {
        HStack(spacing: 4) {
            IconView(note.icon, size: 14, color: note.isSuccess ? Palette.success : Palette.textSecondary)
                .frame(width: 14, height: 14)
            Color.clear.frame(width: 4, height: 1)
            Text(note.summary)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 16)
            ForEach(note.actions, id: \.self) { action in
                RemoteContentLink(title: action.title) { onAction(action) }
            }
        }
        .padding(.top, 6)
        .padding(.trailing, 6)
        .padding(.bottom, 6)
        .padding(.leading, 12)
        .frame(height: 40)
        .background(Palette.window, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// A link of the note: Figma Button Kind=Ghost, no fill or border, padding
/// 5/8/5/8, radius 6, 28 high, the label in Body Medium text/accent, not underlined.
struct RemoteContentLink: View {
    /// The label.
    let title: String
    /// What the link does.
    let action: () -> Void

    /// Whether the pointer is over the link.
    @State private var hovering: Bool = false

    /// The link.
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Typography.bodyMedium)
                .foregroundStyle(Palette.textAccent)
                .lineLimit(1)
                .fixedSize()
                .frame(height: 18)
                .padding(.vertical, 5)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(hovering ? Palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
    }
}
