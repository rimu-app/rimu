import SwiftUI

/// The note of an encrypted message Rimu could not open (Figma "Encryption
/// note", 614:78910), between the From row and the empty body, drawn as the
/// translation note is: 40 high, bg/window, radius 8, padding 6/6/6/12, 4
/// apart, centred. A 14 pt lock (text/tertiary), a 4 pt gap, the summary
/// (Callout, text/secondary), flexible space, then the next step as a ghost
/// button: "Add Key…" when a PGP key for one of the user's accounts is
/// missing, "Open Keychain Access" when a certificate is.
struct EncryptionBar: View {
    /// What the note says and offers.
    let bar: EncryptionNote.Bar
    /// Takes the next step the note offers.
    let onLink: (EncryptionNote.Link) -> Void

    /// The note.
    var body: some View {
        HStack(spacing: 4) {
            IconView(.lock, size: Metrics.scaled(14), color: Palette.textTertiary)
                .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
            Color.clear.frame(width: 4, height: 1)
            Text(bar.summary)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: Metrics.scaled(16))
                .layoutPriority(1)
            Spacer(minLength: 0)
            if let link = bar.link {
                RemoteContentLink(title: link.title) { onLink(link) }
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
