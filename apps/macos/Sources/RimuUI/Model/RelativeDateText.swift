import Foundation

/// A date and time as they stand inside a sentence.
enum RelativeDateText {
    /// "today at 14:05", "yesterday at 09:12" or "12 Dec 2026 at 09:12", as
    /// the Mac formats dates; a relative day is written in lower case.
    ///
    /// - Parameters:
    ///   - date: The date.
    ///   - locale: The locale to format it in.
    /// - Returns: The text.
    static func inSentence(_ date: Date, locale: Locale = .current) -> String {
        let formatter: DateFormatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let plain: String = formatter.string(from: date)
        formatter.doesRelativeDateFormatting = true
        let shown: String = formatter.string(from: date)
        // Only a relative day ("Today at 14:05") changes its first letter.
        return shown == plain ? shown : shown.prefix(1).lowercased() + shown.dropFirst()
    }
}
