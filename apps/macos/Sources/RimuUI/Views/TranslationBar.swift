import SwiftUI

/// The Figma "Translation note" (453:399) inside an expanded message in a
/// language the user does not read and without a remote content note
/// (with one, the two share a line; see `TranslationSegment`), between the
/// From row and the body: 40 high, bg/window, radius 8, padding
/// 6/6/6/12, 4 apart, centred. A 14 pt globe (text/tertiary), a 4 pt gap,
/// the summary (Callout, text/secondary), flexible space, then the state's
/// links as ghost buttons.
struct TranslationBar: View {
    /// What the note says and offers.
    let note: TranslationNote
    /// Called with the link the user chose.
    let onAction: (TranslationAction) -> Void

    /// The note.
    var body: some View {
        HStack(spacing: 4) {
            IconView(.globe, size: Metrics.scaled(14), color: Palette.textTertiary)
                .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
            Color.clear.frame(width: 4, height: 1)
            Text(note.summary)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: Metrics.scaled(16))
                .layoutPriority(1)
            Spacer(minLength: 0)
            ForEach(note.links, id: \.self) { link in
                RemoteContentLink(title: link.title) { onAction(link.action) }
            }
        }
        .padding(.top, 6)
        .padding(.trailing, 6)
        .padding(.bottom, 6)
        .padding(.leading, 12)
        .frame(height: Metrics.scaled(40))
        .background(Palette.window, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}
