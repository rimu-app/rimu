import Foundation

/// A fill-in field of a template: written in braces in the template's text
/// or subject and replaced when the template is inserted into a message.
public enum TemplateField: String, CaseIterable, Sendable {
    /// The first name of the person written to.
    case firstName = "first name"
    /// Their full name.
    case fullName = "full name"
    /// Their e-mail address.
    case emailAddress = "email address"
    /// The first name of the account or address the message is sent from.
    case myFirstName = "my first name"
    /// That account's or address's full name.
    case myFullName = "my full name"
    /// Today's date in the Mac's long date format.
    case date = "date"

    /// The field as it is written: "{first name}".
    public var token: String {
        "{\(rawValue)}"
    }

    /// Whether the field is about the person written to (filled from the
    /// first person in To) and not about the sender or the day.
    public var isTheirs: Bool {
        switch self {
        case .firstName, .fullName, .emailAddress: return true
        case .myFirstName, .myFullName, .date: return false
        }
    }

    /// The field's line in the "Insert Field" menu.
    public var menuTitle: String {
        switch self {
        case .firstName: return "Their First Name"
        case .fullName: return "Their Full Name"
        case .emailAddress: return "Their Email Address"
        case .myFirstName: return "My First Name"
        case .myFullName: return "My Full Name"
        case .date: return "Today’s Date"
        }
    }

    /// The field a brace's content names, ignoring letter case, spaces
    /// around it and how many spaces are inside it.
    ///
    /// - Parameter content: The text between the braces.
    /// - Returns: The field, or `nil` when the braces hold something else.
    public static func named(_ content: String) -> TemplateField? {
        let words: [Substring] = content.lowercased().split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{A0}" })
        return TemplateField(rawValue: words.joined(separator: " "))
    }
}

/// A field found in a text.
public struct TemplateFieldMatch: Equatable, Sendable {
    /// Which field.
    public let field: TemplateField
    /// Where it is, braces included.
    public let range: Range<String.Index>
}

/// What the fields of one message are filled with. A field without a value
/// stays in the text as written.
public struct TemplateFieldValues: Equatable, Sendable {
    /// The value of each field that has one.
    public var values: [TemplateField: String]

    /// Create a set of values; empty ones count as missing.
    ///
    /// - Parameter values: The value by field.
    public init(_ values: [TemplateField: String] = [:]) {
        self.values = values.filter { !$0.value.isEmpty }
    }

    /// The value of a field.
    ///
    /// - Parameter field: The field.
    /// - Returns: Its value, or `nil` when there is none.
    public subscript(field: TemplateField) -> String? {
        values[field]
    }

    /// These values with others added where these have none.
    ///
    /// - Parameter other: The values to add.
    /// - Returns: The union; a field both have keeps this one's value.
    public func merging(_ other: TemplateFieldValues) -> TemplateFieldValues {
        TemplateFieldValues(values.merging(other.values) { mine, _ in mine })
    }
}

/// Finding and filling fields in a text.
public enum TemplateFields {
    /// The longest text between braces that is read as a field name.
    static let maxContentLength: Int = 40

    /// The known fields in a text, in order. Braces that hold anything else,
    /// that span lines or that are not closed are plain text.
    ///
    /// - Parameter text: The text.
    /// - Returns: Each field with its place.
    public static func matches(in text: String) -> [TemplateFieldMatch] {
        var found: [TemplateFieldMatch] = []
        var index: String.Index = text.startIndex
        while let open = text[index...].firstIndex(of: "{") {
            let contentStart: String.Index = text.index(after: open)
            var cursor: String.Index = contentStart
            var length: Int = 0
            var close: String.Index?
            while cursor < text.endIndex, length <= maxContentLength {
                let character: Character = text[cursor]
                if character == "}" {
                    close = cursor
                    break
                }
                if character == "{" || character.isNewline {
                    break
                }
                cursor = text.index(after: cursor)
                length += 1
            }
            if let close, let field = TemplateField.named(String(text[contentStart..<close])) {
                let end: String.Index = text.index(after: close)
                found.append(TemplateFieldMatch(field: field, range: open..<end))
                index = end
            } else {
                // Not a field: go on right after this brace (the next one may open a field).
                index = contentStart
            }
        }
        return found
    }

    /// The first known field in a text, as it is written there.
    ///
    /// - Parameter text: The text.
    /// - Returns: The field with its braces ("{First  Name}"), or `nil` when there is none.
    public static func firstWritten(in text: String) -> String? {
        matches(in: text).first.map { String(text[$0.range]) }
    }

    /// The places of the known fields in a text, in UTF-16 units (for a text view).
    ///
    /// - Parameter text: The text.
    /// - Returns: One range per field, in order.
    public static func ranges(in text: String) -> [NSRange] {
        matches(in: text).map { NSRange($0.range, in: text) }
    }

    /// Fill the fields of a text.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - values: What to put for each field.
    /// - Returns: The text with every field that has a value replaced by it;
    ///   the others stay as written.
    public static func fill(_ text: String, with values: TemplateFieldValues) -> String {
        var result: String = ""
        var index: String.Index = text.startIndex
        for match in matches(in: text) {
            guard let value = values[match.field] else {
                continue
            }
            result += text[index..<match.range.lowerBound]
            result += value
            index = match.range.upperBound
        }
        result += text[index...]
        return result
    }

    /// The fields of a text that the values leave unfilled.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - values: The values at hand.
    /// - Returns: Each such field once, in the order of first appearance.
    public static func unfilled(in text: String, with values: TemplateFieldValues) -> [TemplateField] {
        var seen: [TemplateField] = []
        for match in matches(in: text) where values[match.field] == nil && !seen.contains(match.field) {
            seen.append(match.field)
        }
        return seen
    }

    /// Today's date as the "date" field writes it: the Mac's long date format.
    ///
    /// - Parameters:
    ///   - date: The day.
    ///   - locale: The format's locale.
    ///   - timeZone: The time zone the day is read in.
    /// - Returns: "15 December 2026" on a day-first Mac.
    public static func dateText(
        _ date: Date, locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let formatter: DateFormatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }
}
