import CoreGraphics
import SwiftUI

/// One vector of an icon: SVG path strings drawn at an offset inside the 16x16 box.
public struct IconLayer: Equatable, Sendable {
    /// Horizontal offset in the 16x16 box.
    public let x: CGFloat
    /// Vertical offset in the 16x16 box.
    public let y: CGFloat
    /// SVG path data using only M, L, C and Z.
    public let paths: [String]
}

/// The two vectors of an icon.
public struct IconGeometry: Equatable, Sendable {
    /// The tinted facet (filled, no stroke), if the icon has one.
    public let facet: IconLayer?
    /// The stroked lines.
    public let lines: IconLayer
}

/// Parses the SVG path subset Figma exports for the icons (M, L, C, Z with
/// absolute coordinates, separated by spaces or commas).
public enum IconPathParser {
    /// A parse failure.
    public enum ParseError: Error, Equatable {
        /// A command letter other than M, L, C or Z.
        case unsupportedCommand(Character)
        /// A command without enough numbers.
        case missingNumbers(Character)
        /// A number that does not parse, or numbers before any command.
        case badToken(String)
    }

    /// Parse path data into a SwiftUI path.
    ///
    /// - Parameters:
    ///   - data: The SVG path data.
    ///   - offset: Added to every point (the vector's position in the icon box).
    /// - Returns: The path.
    /// - Throws: `ParseError` for anything outside the supported subset.
    public static func parse(_ data: String, offset: CGPoint = .zero) throws -> Path {
        var path: Path = Path()
        var tokens: [String] = tokenize(data)
        tokens.reverse()
        var command: Character?
        while let token = tokens.popLast() {
            if let letter = token.first, token.count == 1, letter.isLetter {
                command = letter
                if letter == "Z" || letter == "z" {
                    path.closeSubpath()
                }
                continue
            }
            tokens.append(token)
            guard let current = command else {
                throw ParseError.badToken(token)
            }
            switch current {
            case "M":
                path.move(to: try point(&tokens, offset, current))
                command = "L"
            case "L":
                path.addLine(to: try point(&tokens, offset, current))
            case "C":
                let control1: CGPoint = try point(&tokens, offset, current)
                let control2: CGPoint = try point(&tokens, offset, current)
                let end: CGPoint = try point(&tokens, offset, current)
                path.addCurve(to: end, control1: control1, control2: control2)
            case "Z", "z":
                throw ParseError.badToken(token)
            default:
                // Deliberate fallback: path letters are an open set; only M, L, C, Z are supported.
                throw ParseError.unsupportedCommand(current)
            }
        }
        if let command, !"MLCZz".contains(command) {
            throw ParseError.unsupportedCommand(command)
        }
        return path
    }

    /// Split path data into command letters and numbers.
    ///
    /// - Parameter data: The path data.
    /// - Returns: The tokens in order.
    static func tokenize(_ data: String) -> [String] {
        var tokens: [String] = []
        var number: String = ""
        func flush() {
            if !number.isEmpty {
                tokens.append(number)
                number = ""
            }
        }
        for character in data {
            if character.isLetter && character != "e" {
                flush()
                tokens.append(String(character))
            } else if character == " " || character == "," || character.isNewline {
                flush()
            } else if character == "-" && !number.isEmpty && number.last != "e" {
                flush()
                number.append(character)
            } else {
                number.append(character)
            }
        }
        flush()
        return tokens
    }

    /// Read one point from the reversed token stack.
    ///
    /// - Parameters:
    ///   - tokens: Remaining tokens, last element first.
    ///   - offset: Added to the point.
    ///   - command: The command, for errors.
    /// - Returns: The point.
    /// - Throws: `ParseError` when two numbers are not available.
    private static func point(_ tokens: inout [String], _ offset: CGPoint, _ command: Character) throws -> CGPoint {
        guard let xText = tokens.popLast(), let yText = tokens.popLast() else {
            throw ParseError.missingNumbers(command)
        }
        guard let x = Double(xText), let y = Double(yText) else {
            throw ParseError.missingNumbers(command)
        }
        return CGPoint(x: CGFloat(x) + offset.x, y: CGFloat(y) + offset.y)
    }
}

extension IconLayer {
    /// The layer's paths combined and moved to its offset; malformed data draws nothing.
    public var path: Path {
        var combined: Path = Path()
        for data in paths {
            if let parsed = try? IconPathParser.parse(data, offset: CGPoint(x: x, y: y)) {
                combined.addPath(parsed)
            }
        }
        return combined
    }
}
