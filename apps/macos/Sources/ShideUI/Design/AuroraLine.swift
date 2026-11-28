import SwiftUI

/// A thin green-blue-violet gradient line, the aurora flourish above the sync status.
public struct AuroraLine: View {
    /// Create the line.
    public init() {}

    /// The one-and-a-half-point gradient bar.
    public var body: some View {
        LinearGradient(
            colors: [Palette.auroraGreen, Palette.auroraBlue, Palette.auroraViolet],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(height: 1.5)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}
