import Foundation

/// The six shapes an account can show in place of its icon (Figma "Account
/// shape"), in the picker's order. The raw value is the stored name.
public enum AccountShapeKind: String, CaseIterable, Sendable {
    /// A filled circle.
    case circle
    /// A circle with a hole.
    case ring
    /// A square with rounded corners.
    case square
    /// A square turned 45 degrees.
    case diamond
    /// A triangle, point up.
    case triangle
    /// A plus sign.
    case cross

    /// The shape's name for VoiceOver.
    public var title: String {
        rawValue.capitalized
    }
}

/// The six colours of an account's shape (marker/*), in the picker's order.
/// The raw value is the stored name.
public enum AccountShapeColor: String, CaseIterable, Sendable {
    /// marker/blue.
    case blue
    /// marker/green.
    case green
    /// marker/amber.
    case amber
    /// marker/coral.
    case coral
    /// marker/pink.
    case pink
    /// marker/violet.
    case violet

    /// The theme token it is drawn with.
    public var token: ThemeToken {
        switch self {
        case .blue: return .markerBlue
        case .green: return .markerGreen
        case .amber: return .markerAmber
        case .coral: return .markerCoral
        case .pink: return .markerPink
        case .violet: return .markerViolet
        }
    }

    /// The colour's name for VoiceOver.
    public var title: String {
        rawValue.capitalized
    }
}

/// A shape in a colour, as an account shows it in place of its icon.
public struct AccountShape: Hashable, Sendable {
    /// The shape.
    public let kind: AccountShapeKind
    /// Its colour.
    public let color: AccountShapeColor

    /// Create a shape.
    ///
    /// - Parameters:
    ///   - kind: The shape.
    ///   - color: Its colour.
    public init(kind: AccountShapeKind, color: AccountShapeColor) {
        self.kind = kind
        self.color = color
    }

    /// Read a shape from its stored name.
    ///
    /// - Parameter storedName: The name, for example "circle.blue"; `nil` is
    ///   returned for anything but a known shape and a known colour.
    public init?(storedName: String) {
        let parts: [Substring] = storedName.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let kind = AccountShapeKind(rawValue: String(parts[0])),
            let color = AccountShapeColor(rawValue: String(parts[1]))
        else {
            return nil
        }
        self.init(kind: kind, color: color)
    }

    /// The name the shape is stored under, for example "circle.blue".
    public var storedName: String {
        "\(kind.rawValue).\(color.rawValue)"
    }
}

/// What stands for an account wherever it is named: its icon or its shape,
/// never both.
public enum AccountMark: Hashable, Sendable {
    /// The account's line icon.
    case icon(Icon)
    /// The account's coloured shape.
    case shape(AccountShape)
}

/// The rules for account shapes.
public enum AccountShapes {
    /// The colour for an account's first shape: the first in the picker's
    /// order that no other account uses, or blue when every colour is used.
    ///
    /// - Parameter taken: The colours of the other accounts' shapes.
    /// - Returns: The colour.
    public static func firstUnusedColor(taken: Set<AccountShapeColor>) -> AccountShapeColor {
        AccountShapeColor.allCases.first { !taken.contains($0) } ?? .blue
    }
}

extension Theme {
    /// Whether every account shape has the same colour, in light and in dark
    /// mode (Mono). Choosing between the colours then changes nothing on screen.
    public var hasOneShapeColor: Bool {
        [light, dark].allSatisfy { set in
            Set(AccountShapeColor.allCases.map { set[$0.token] }).count == 1
        }
    }
}

/// Moving a choice along a row of the "Icon or shape" picker with the arrow keys.
public enum AccountPickerRow {
    /// The choice one or more cells along a row, stopping at its ends.
    ///
    /// - Parameters:
    ///   - chosen: The chosen cell, or `nil` when the row has none.
    ///   - choices: The row's cells in order; must not be empty.
    ///   - step: Cells to move; negative moves left.
    /// - Returns: The choice there; the first cell when none of the row's is chosen.
    public static func neighbour<Choice: Equatable>(of chosen: Choice?, in choices: [Choice], step: Int) -> Choice {
        guard let chosen, let index = choices.firstIndex(of: chosen) else {
            return choices[0]
        }
        return choices[min(max(index + step, 0), choices.count - 1)]
    }
}
