import SwiftUI

/// A quiet centred message for empty and error states.
struct EmptyStateView: View {
    /// The icon shown above the title.
    let icon: Icon
    /// One short line.
    let title: String
    /// Optional detail; Markdown (for example `code`) is rendered.
    let message: String?

    /// Create the view.
    ///
    /// - Parameters:
    ///   - icon: The icon.
    ///   - title: The headline.
    ///   - message: The detail, if any.
    init(icon: Icon, title: String, message: String? = nil) {
        self.icon = icon
        self.title = title
        self.message = message
    }

    /// Icon, title and detail, centred in the available space.
    var body: some View {
        VStack(spacing: 8) {
            IconView(icon, size: Metrics.scaled(24), color: Palette.textTertiary)
            Text(title)
                .font(Typography.bodyMedium)
                .foregroundStyle(Palette.textSecondary)
            if let message {
                Text(LocalizedStringKey(message))
                    .font(Typography.callout)
                    .foregroundStyle(Palette.textTertiary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
