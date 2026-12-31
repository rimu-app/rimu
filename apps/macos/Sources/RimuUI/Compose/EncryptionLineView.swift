import SwiftUI

/// The line about encryption in the compose window's bottom bar and the
/// quick reply's actions row (Figma "71 · Sending encrypted mail",
/// "Encryption line"), where the "Add signature" checkbox is otherwise: "No
/// key for Tomás Ruiz." (Caption, status/danger), then 12 apart "Add key…"
/// and "Don’t encrypt" (Caption Medium, text/accent); or "Anna Petrova has a
/// new key." in status/warning. After a Send held back with Reduce Motion on
/// the text gets a status/danger-soft background instead of the shake or the
/// glow, as the missing attachment line does.
struct EncryptionLineView: View {
    /// What it says.
    let line: EncryptionLine
    /// Whether the text has the red background.
    let highlighted: Bool
    /// The space before the text when not highlighted.
    let inset: CGFloat
    /// Asks for a person's key file, by address.
    let onAddKey: (String) -> Void
    /// Opens the lock.
    let onStopEncrypting: () -> Void

    /// The text with as many of its links as fit: "Don’t encrypt" goes
    /// first, as the lock does the same.
    var body: some View {
        switch line {
        case .problem(_, let address):
            ViewThatFits(in: .horizontal) {
                content(address: address, offersStop: true)
                content(address: address, offersStop: false)
                content(address: nil, offersStop: false)
            }
            .help(line.text)
        case .newKey:
            content(address: nil, offersStop: false)
                .help(line.text)
        }
    }

    /// The text and some links.
    ///
    /// - Parameters:
    ///   - address: Whose key "Add key…" asks for; `nil` for no such link.
    ///   - offersStop: Whether "Don’t encrypt" shows.
    /// - Returns: The line.
    private func content(address: String?, offersStop: Bool) -> some View {
        HStack(spacing: 12) {
            Text(line.text)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(color)
                .lineLimit(1)
                .padding(.vertical, highlighted ? 4 : 0)
                .padding(.horizontal, highlighted ? 8 : 0)
                .background(
                    highlighted ? Palette.dangerSoft : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .padding(.leading, highlighted ? 0 : inset)
            if let address {
                link(OutgoingEncryptionText.addKey) { onAddKey(address) }
            }
            if offersStop {
                link(OutgoingEncryptionText.dontEncrypt, action: onStopEncrypting)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The text's colour.
    private var color: Color {
        switch line {
        case .problem: return Palette.danger
        case .newKey: return Palette.warning
        }
    }

    /// A link after the text.
    ///
    /// - Parameters:
    ///   - title: Its title.
    ///   - action: What it does.
    /// - Returns: The link.
    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(Typography.captionMedium)
            .tracking(Typography.captionTracking)
            .foregroundStyle(Palette.textAccent)
            .fixedSize()
    }
}
