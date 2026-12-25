import Foundation

/// Which values the core accepts after the operators for dates, ages and
/// sizes (`crates/rimu-search/src/dates.rs`, `sizes.rs`). One it does not
/// accept makes the whole token plain text.
enum SearchFilterValues {
    /// Whether a date operator's value is valid, as the core reads it:
    /// `today`, `yesterday`, `Nd`, `YYYY`, `YYYY-MM` or `YYYY-MM-DD` (also
    /// with `/` or `.`), or with the year last `D.M.YYYY`, `M/D/YYYY` and,
    /// when the first number can only be the day, `D/M/YYYY`.
    ///
    /// - Parameter value: The value, lower-cased.
    /// - Returns: `true` when the core accepts it.
    static func isDate(_ value: String) -> Bool {
        if value == "today" || value == "yesterday" {
            return true
        }
        if value.hasSuffix("d"), let days = Int(value.dropLast()), (0...36_500).contains(days) {
            return true
        }
        let parts: [Substring] = value.split(omittingEmptySubsequences: false, whereSeparator: { "-/.".contains($0) })
        if parts.count == 3, parts[2].count == 4, Int(parts[2]) != nil, let first = Int(parts[0]), let second = Int(parts[1]) {
            let separators: String = value.filter { "-/.".contains($0) }
            let dayFirst: Bool = separators == ".." || (separators == "//" && first > 12)
            guard dayFirst || separators == "//" else {
                return false
            }
            let (day, month): (Int, Int) = dayFirst ? (first, second) : (second, first)
            return (1...12).contains(month) && (1...31).contains(day)
        }
        guard let year = parts.first, year.count == 4, Int(year) != nil, parts.count <= 3 else {
            return false
        }
        if parts.count >= 2 {
            guard let month = Int(parts[1]), (1...12).contains(month) else {
                return false
            }
        }
        if parts.count == 3 {
            guard let day = Int(parts[2]), (1...31).contains(day) else {
                return false
            }
        }
        return true
    }

    /// Whether an age is valid: a whole number of days (`d`), weeks (`w`),
    /// months (`m`) or years (`y`), at most 100 years.
    ///
    /// - Parameter value: The value, lower-cased.
    /// - Returns: `true` when the core accepts it.
    static func isAge(_ value: String) -> Bool {
        let trimmed: String = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let unit = trimmed.last, let count = wholeNumber(trimmed.dropLast()) else {
            return false
        }
        switch unit {
        case "d": return count <= 36_500
        case "w": return count <= 36_500 / 7
        case "m": return count <= 1_200
        case "y": return count <= 100
        default:
            // The value is arbitrary user text; anything else is no unit.
            return false
        }
    }

    /// The bytes a size stands for: a whole number of them, of thousands
    /// (`k`, `kb`) or of millions (`m`, `mb`).
    ///
    /// - Parameter value: The value, lower-cased.
    /// - Returns: The bytes, or `nil` when the core does not accept it.
    static func bytes(_ value: String) -> UInt64? {
        let trimmed: String = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits: Substring = trimmed.prefix { $0.isASCII && $0.isNumber }
        let unit: UInt64
        switch trimmed.dropFirst(digits.count) {
        case "": unit = 1
        case "k", "kb": unit = 1_000
        case "m", "mb": unit = 1_000_000
        default:
            // The value is arbitrary user text; anything else is no unit.
            return nil
        }
        guard let count = wholeNumber(digits) else {
            return nil
        }
        let (bytes, overflow): (UInt64, Bool) = count.multipliedReportingOverflow(by: unit)
        return overflow ? nil : bytes
    }

    /// A number written in ASCII digits only.
    ///
    /// - Parameter digits: The text.
    /// - Returns: The number, or `nil` for anything else and for one too large.
    private static func wholeNumber(_ digits: Substring) -> UInt64? {
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        return UInt64(digits)
    }
}
