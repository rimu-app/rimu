import SwiftUI

/// A quiet centred message for empty and error states.
struct EmptyStateView: View {
    /// The SF Symbol shown above the title.
    let systemImage: String
    /// One short line.
    let title: String
    /// Optional detail; Markdown (for example `code`) is rendered.
    let message: String?

    /// Create the view.
    ///
    /// - Parameters:
    ///   - systemImage: The SF Symbol.
    ///   - title: The headline.
    ///   - message: The detail, if any.
    init(systemImage: String, title: String, message: String? = nil) {
        self.systemImage = systemImage
        self.title = title
        self.message = message
    }

    /// Symbol, title and detail, centred in the available space.
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(Palette.textTertiary)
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
