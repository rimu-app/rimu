import SwiftUI

/// The eight soft colours of initials avatars (Figma "Avatars · colours":
/// "INITIALS · 8 COLOURS, PICKED FROM THE ADDRESS"), in the frame's order.
public enum AvatarColor: Int, CaseIterable, Sendable {
    /// avatar/blue.
    case blue
    /// avatar/teal.
    case teal
    /// avatar/green.
    case green
    /// avatar/amber.
    case amber
    /// avatar/coral.
    case coral
    /// avatar/pink.
    case pink
    /// avatar/violet.
    case violet
    /// avatar/slate.
    case slate

    /// The colour for a sender, picked from the address so one person always
    /// gets the same colour: FNV-1a (32-bit) over the UTF-8 of the trimmed,
    /// lower-cased address, modulo eight, in the order above. Without an
    /// address the display name is hashed the same way.
    ///
    /// - Parameter key: The sender's address (or name when there is none).
    /// - Returns: The colour.
    public static func picked(for key: String) -> AvatarColor {
        let normalized: String = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var hash: UInt32 = 0x811C_9DC5
        for byte: UInt8 in normalized.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        let index: Int = Int(hash % UInt32(allCases.count))
        guard let color = AvatarColor(rawValue: index) else {
            preconditionFailure("The index is below the case count")
        }
        return color
    }

    /// The avatar fill (avatar/<colour>-bg).
    public var background: Color {
        switch self {
        case .blue: return Palette.avatarBlueBackground
        case .teal: return Palette.avatarTealBackground
        case .green: return Palette.avatarGreenBackground
        case .amber: return Palette.avatarAmberBackground
        case .coral: return Palette.avatarCoralBackground
        case .pink: return Palette.avatarPinkBackground
        case .violet: return Palette.avatarVioletBackground
        case .slate: return Palette.avatarSlateBackground
        }
    }

    /// The initials colour (avatar/<colour>-fg).
    public var foreground: Color {
        switch self {
        case .blue: return Palette.avatarBlueForeground
        case .teal: return Palette.avatarTealForeground
        case .green: return Palette.avatarGreenForeground
        case .amber: return Palette.avatarAmberForeground
        case .coral: return Palette.avatarCoralForeground
        case .pink: return Palette.avatarPinkForeground
        case .violet: return Palette.avatarVioletForeground
        case .slate: return Palette.avatarSlateForeground
        }
    }
}
