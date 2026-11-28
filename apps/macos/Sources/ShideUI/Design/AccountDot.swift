import SwiftUI

/// The Figma "Account dot": an 8 pt circle in the account's colour, centred in a 16 pt slot.
public struct AccountDot: View {
    /// The account's position in the sidebar (picks the colour).
    let index: Int

    /// Create a dot.
    ///
    /// - Parameter index: The account's position.
    public init(index: Int) {
        self.index = index
    }

    /// The dot in its slot.
    public var body: some View {
        Circle()
            .fill(Palette.accountColor(at: index))
            .frame(width: 8, height: 8)
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
    }
}
