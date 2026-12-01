import Foundation

/// One theme colour: 8-bit sRGB red, green, blue and alpha, packed as
/// 0xRRGGBBAA. Theme files write it as `#RRGGBB` (opaque) or `#RRGGBBAA`.
public struct ThemeColor: Equatable, Hashable, Sendable {
    /// The colour as 0xRRGGBBAA.
    public let rgba: UInt32

    /// Create a colour.
    ///
    /// - Parameter rgba: 0xRRGGBBAA.
    public init(rgba: UInt32) {
        self.rgba = rgba
    }

    /// Red, 0...255.
    public var red: UInt8 { UInt8((rgba >> 24) & 0xFF) }
    /// Green, 0...255.
    public var green: UInt8 { UInt8((rgba >> 16) & 0xFF) }
    /// Blue, 0...255.
    public var blue: UInt8 { UInt8((rgba >> 8) & 0xFF) }
    /// Alpha, 0...255 (255 is opaque).
    public var alpha: UInt8 { UInt8(rgba & 0xFF) }

    /// Read `#RRGGBB` or `#RRGGBBAA` (hex digits in either case).
    ///
    /// - Parameter hex: The text.
    /// - Returns: The colour, or `nil` when the text is anything else.
    public init?(hex: String) {
        let digits: Substring = hex.dropFirst()
        guard hex.first == "#", digits.count == 6 || digits.count == 8,
            digits.allSatisfy({ $0.isASCII && $0.isHexDigit }),
            let value: UInt32 = UInt32(digits, radix: 16)
        else { return nil }
        self.rgba = digits.count == 6 ? (value << 8) | 0xFF : value
    }

    /// The colour as theme-file text: `#RRGGBB` when opaque, else `#RRGGBBAA`, upper case.
    public var hex: String {
        alpha == 0xFF ? String(format: "#%06X", rgba >> 8) : String(format: "#%08X", rgba)
    }

    /// The colour as a CSS value: `#rrggbb` when opaque, else `#rrggbbaa`.
    public var css: String {
        hex.lowercased()
    }
}
