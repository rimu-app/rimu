import SwiftUI

/// The title of an add-account screen (Title, a 22 pt line) over the text
/// under it (Body, text/secondary, 18 pt a line), 4 apart.
struct OnboardingHeading: View {
    /// The title.
    let title: String
    /// The text under it.
    let subtitle: String

    /// Title over text.
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(Typography.title)
                .tracking(Typography.titleTracking)
                .foregroundStyle(Palette.textPrimary)
                .frame(minHeight: Metrics.scaled(22))
            Text(subtitle)
                .font(Typography.body)
                .foregroundStyle(Palette.textSecondary)
                // Body is 13/18 in the design: 2 between lines and 1 above and below the 16 pt line.
                .lineSpacing(2)
                .padding(.vertical, 1)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
