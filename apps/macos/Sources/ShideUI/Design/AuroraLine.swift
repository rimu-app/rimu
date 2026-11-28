import SwiftUI

/// The aurora flourish above the sync status: 2 pt, radius 1, 70% opacity,
/// green to blue to violet.
public struct AuroraLine: View {
    /// Create the line.
    public init() {}

    /// The gradient bar.
    public var body: some View {
        LinearGradient(
            colors: [Palette.auroraGreen, Palette.auroraBlue, Palette.auroraViolet],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(height: 2)
        .clipShape(RoundedRectangle(cornerRadius: 1))
        .opacity(0.7)
        .accessibilityHidden(true)
    }
}
