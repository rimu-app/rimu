import SwiftUI

/// The quiet "Remote content blocked" note with a Load button.
struct RemoteContentBar: View {
    /// Called when the user chooses to load remote content for this message.
    let onLoad: () -> Void

    /// One line with the note and the button.
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo")
                .foregroundStyle(Palette.textTertiary)
            Text("Remote content blocked")
                .foregroundStyle(Palette.textSecondary)
            Spacer()
            Button("Load", action: onLoad)
                .buttonStyle(.link)
                .foregroundStyle(Palette.accent)
                .help("Load remote images for this message only")
        }
        .font(Typography.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
