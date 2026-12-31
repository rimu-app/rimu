import SwiftUI

/// The compose window's note that an encrypted original was left out (Figma
/// "Encrypted original note", 650:86303), where the original's card goes:
/// drawn as the encryption note of a message is, 40 high, bg/window, radius
/// 8, padding 6/6/6/12, 4 apart. A 14 pt lock (text/tertiary), a 4 pt gap,
/// "Encrypted · original left out" (Callout, text/secondary), flexible
/// space, then "Include unencrypted" ("Include" in an encrypted answer) as
/// a ghost button.
struct ComposeEncryptedOriginalBar: View {
    /// The link's title (`ComposeModel.includeOriginalTitle`).
    let title: String
    /// Puts the original into the draft.
    let onInclude: () -> Void

    /// The note.
    var body: some View {
        HStack(spacing: 4) {
            IconView(.lock, size: Metrics.scaled(14), color: Palette.textTertiary)
                .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
            Color.clear.frame(width: 4, height: 1)
            Text(EncryptedOriginalText.leftOut)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: Metrics.scaled(16))
                .layoutPriority(1)
            Spacer(minLength: 0)
            RemoteContentLink(title: title, action: onInclude)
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
