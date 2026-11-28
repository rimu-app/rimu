import SwiftUI

/// The quiet sync status at the bottom of the sidebar, under an aurora line.
struct StatusLine: View {
    /// The status to show.
    let status: SyncStatus

    /// The aurora line, a small state dot and the status text.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AuroraLine()
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Text(status.text)
                    .font(Typography.caption)
                    .foregroundStyle(status.isFailure ? Palette.warning : Palette.textTertiary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .help(status.text)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .accessibilityElement(children: .combine)
    }

    /// Green when idle, accent while syncing, warning after a failure.
    private var dotColor: Color {
        switch status {
        case .idle:
            return Palette.success
        case .syncing:
            return Palette.accent
        case .failed:
            return Palette.warning
        }
    }
}
