import Foundation

/// How many levels of quoted earlier messages a mail shows when it is
/// opened (Settings › General, "Show quoted messages"). Level 1 is the
/// message being answered, level 2 the one quoted inside it, and so on;
/// the rest stay folded behind their three-dot button.
public enum ShownQuotes: Int, CaseIterable, Sendable {
    /// Every quoted message starts folded. The default.
    case none = 0
    /// The message being answered is shown.
    case one = 1
    /// Two levels are shown.
    case two = 2
    /// Every quoted message is shown.
    case all = -1

    /// The choices in menu order.
    public static let allCases: [ShownQuotes] = [.none, .one, .two, .all]

    /// The label in the pop-up button and its menu.
    public var title: String {
        switch self {
        case .none:
            return "None"
        case .one:
            return "1 level"
        case .two:
            return "2 levels"
        case .all:
            return "All"
        }
    }

    /// How many levels start shown, as the core counts them.
    var levels: UInt32 {
        switch self {
        case .none, .one, .two:
            return UInt32(rawValue)
        case .all:
            return .max
        }
    }

    /// Whether a quoted message of a level starts shown.
    ///
    /// - Parameter level: The level, from 1.
    /// - Returns: `true` when the level is within the choice.
    public func shows(level: Int) -> Bool {
        switch self {
        case .none:
            return false
        case .one:
            return level <= 1
        case .two:
            return level <= 2
        case .all:
            return true
        }
    }
}

/// Opens the folded quotes of a rendered message document.
///
/// The core wraps each quoted earlier message in
/// `<details class="rimu-quote" data-rimu-level="N">` with a three-dot
/// `<summary>` (`rimu_render::quotes`), closed unless it holds a search
/// match. The app decides which levels start open by rewriting those
/// opening tags; a mail cannot write one itself, because the sanitizer
/// drops every `data-*` attribute.
public enum QuoteFolding {
    /// The start of a folded quote's opening tag, up to the level number
    /// (`rimu_render::QUOTE_OPEN_PREFIX`).
    static let openPrefix: String = "<details class=\"rimu-quote\" data-rimu-level=\""
    /// After the level number in a closed quote, up to the button's dots
    /// (the start of `rimu_render::QUOTE_OPEN_SUFFIX`).
    static let closedSuffix: String = "\"><summary class=\"rimu-quote-toggle\" title=\"Show Quoted Text\">"
    /// The same for a quote that starts open
    /// (the start of `rimu_render::QUOTE_OPEN_SUFFIX_SHOWN`).
    static let shownSuffix: String = "\" open><summary class=\"rimu-quote-toggle\" title=\"Hide Quoted Text\">"

    /// The quotes that start open in a document.
    ///
    /// - Parameter document: A document from `renderMessage`, also after `showing`.
    /// - Returns: Their places among all folded quotes, in document order from 0.
    static func openQuotes(in document: String) -> [Int] {
        document.components(separatedBy: openPrefix).dropFirst().enumerated().compactMap { place, rest in
            rest.drop { $0.isASCII && $0.isNumber }.hasPrefix(shownSuffix) ? place : nil
        }
    }

    /// A document with the quotes of the chosen levels opened.
    ///
    /// - Parameters:
    ///   - shown: How many levels start shown.
    ///   - document: A document from `renderMessage`.
    /// - Returns: The document, each closed quote of a shown level now open
    ///   with the button's tooltip "Hide Quoted Text". Quotes that are open
    ///   already and everything else are unchanged.
    public static func showing(_ shown: ShownQuotes, in document: String) -> String {
        guard shown != .none, document.contains(openPrefix) else {
            return document
        }
        var result: String = ""
        result.reserveCapacity(document.utf8.count + 64)
        var rest: Substring = document[...]
        while let prefix = rest.range(of: openPrefix) {
            result += rest[..<prefix.upperBound]
            rest = rest[prefix.upperBound...]
            let digits: Substring = rest.prefix { $0.isASCII && $0.isNumber }
            let after: Substring = rest[digits.endIndex...]
            if let level = Int(digits), shown.shows(level: level), after.hasPrefix(closedSuffix) {
                result += digits
                result += shownSuffix
                rest = after.dropFirst(closedSuffix.count)
            }
        }
        result += rest
        return result
    }
}
