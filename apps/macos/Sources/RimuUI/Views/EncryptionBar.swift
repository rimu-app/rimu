import SwiftUI

/// The note of an encrypted message Rimu could not open (Figma "Encryption
/// note", 614:78910), between the From row and the empty body, drawn as the
/// translation note is: 40 high, bg/window, radius 8, padding 6/6/6/12, 4
/// apart, centred. A 14 pt lock (text/tertiary), a 4 pt gap, the summary
/// (Callout, text/secondary), flexible space, then "Add Key…" as a ghost
/// button when a PGP key for one of the user's accounts is what is missing.
struct EncryptionBar: View {
    /// What the note says and offers.
    let bar: EncryptionNote.Bar
    /// Opens the settings of the account with the given address ("Add Key…").
    let onAddKey: (String) -> Void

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
            if let address = bar.addKeyAddress {
                RemoteContentLink(title: EncryptionNote.Bar.addKey) { onAddKey(address) }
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
