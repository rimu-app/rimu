import Foundation
import ShideCore

/// A whitespace-separated piece of the search text (double quotes keep
/// spaces inside), in UTF-16 offsets as the field editor reports them.
public struct SearchToken: Equatable, Sendable {
    /// Where it starts.
    public let start: Int
    /// Where it ends (exclusive).
    public let end: Int
    /// Its text.
    public let text: String
}

/// What the text at the caret asks the hint panel for.
public enum SearchHintContext: Equatable, Sendable {
    /// Nothing to suggest (a word that is not the start of an operator).
    case none
    /// Operators starting with `prefix` (empty: all of them).
    case operators(prefix: String)
    /// Values of `operator` (lower-cased, without the colon) starting with `partial`.
    case value(operator: String, partial: String)
}

/// The search text and caret after a row was chosen.
public struct SearchEdit: Equatable, Sendable {
    /// The new text.
    public let text: String
    /// The new caret, a UTF-16 offset.
    public let caret: Int
}

/// What the value lists draw from: the app's mailboxes, accounts and the
/// people the core suggested for the typed value.
public struct SearchHintSources: Equatable, Sendable {
    /// A mailbox and the account it belongs to.
    public struct Mailbox: Equatable, Sendable {
        /// Its name as the core knows it (the folder or label path).
        public let name: String
        /// Its account's address.
        public let accountEmail: String
    }

    /// Every mailbox of every account, in sidebar order.
    public var mailboxes: [Mailbox]
    /// Every account's address.
    public var accountEmails: [String]
    /// People matching the typed `from:`/`to:`/`cc:` value, ranked by the core.
    public var people: [Person]

    /// Make the sources.
    ///
    /// - Parameters:
    ///   - mailboxes: Every mailbox, in sidebar order.
    ///   - accountEmails: Every account's address.
    ///   - people: People for the typed value.
    public init(mailboxes: [Mailbox] = [], accountEmails: [String] = [], people: [Person] = []) {
        self.mailboxes = mailboxes
        self.accountEmails = accountEmails
        self.people = people
    }
}

/// One row of the hint panel.
public struct SearchHintRow: Equatable, Identifiable, Sendable {
    /// A person row's two texts.
    public struct PersonLine: Equatable, Sendable {
        /// The name (or the address when there is none).
        public let name: String
        /// The address.
        public let email: String
    }

    /// What choosing the row does.
    public enum Choice: Equatable, Sendable {
        /// Insert operator text; `operators` are the candidates for a typed
        /// prefix (the first is used without one); the caret goes
        /// `caretFromEnd` before the inserted text's end.
        case insert(operators: [String], caretFromEnd: Int)
        /// Complete the token's value with this text.
        case value(String)
    }

    /// Stable id within its list.
    public let id: String
    /// The code chips (operator and value rows).
    public let chips: [String]
    /// The description after the 250 pt column, if any.
    public let detail: String?
    /// The person, for people rows.
    public let person: PersonLine?
    /// What choosing it does.
    public let choice: Choice
}

/// The rows the panel shows, with their header and footer kind.
public struct SearchHintList: Equatable, Sendable {
    /// Which footer and keys apply.
    public enum Mode: Equatable, Sendable {
        /// Operator rows: Enter inserts ("↑↓ select, Enter insert, esc close").
        case operators
        /// Values: Enter or Tab completes the highlighted value ("↑↓ select, Enter complete, esc close").
        case values
    }

    /// The header (Section style), if any.
    public let header: String?
    /// The rows, never empty.
    public let rows: [SearchHintRow]
    /// Which footer and keys apply.
    public let mode: Mode
}

/// The pure rules of the search hint panel: the token at the caret, which
/// list to show, and what choosing a row does to the text.
public enum SearchHints {
    /// Operators whose values the panel lists.
    static let valueOperators: Set<String> = ["from", "to", "cc", "after", "before", "in", "account", "is", "has"]

    /// The Figma "Search, operator hints" rows, in order.
    static let operatorRows: [SearchHintRow] = [
        row("from", ["from:anna"], "From a person", insert: ["from:"]),
        row("to", ["to:mira"], "To or Cc", insert: ["to:"]),
        row("subject", ["subject:invoice"], "In the subject", insert: ["subject:"]),
        row("has", ["has:attachment"], "With an attachment", insert: ["has:attachment"]),
        row("filename", ["filename:pdf"], "Attachment name", insert: ["filename:"]),
        row("dates", ["after:2026-11", "before:2026-12"], "Between dates", insert: ["after:", "before:"]),
        row("in", ["in:archive"], "In a folder or label", insert: ["in:"]),
        row("account", ["account:work"], "One account", insert: ["account:"]),
        row("is", ["is:unread", "is:starred"], "Unread or starred", insert: ["is:"]),
        row("phrase", ["\"exact phrase\""], "Words in this order", insert: ["\"\""], caretFromEnd: 1),
        row("without", ["-word"], "Without this word", insert: ["-"]),
        row("or", ["a OR b"], "Either one", insert: [" OR "]),
    ]

    /// An operator row.
    ///
    /// - Parameters:
    ///   - id: The row id.
    ///   - chips: The example chips.
    ///   - detail: The description.
    ///   - insert: The operator texts it inserts.
    ///   - caretFromEnd: How far before the end the caret lands.
    /// - Returns: The row.
    private static func row(_ id: String, _ chips: [String], _ detail: String, insert: [String], caretFromEnd: Int = 0) -> SearchHintRow {
        SearchHintRow(id: id, chips: chips, detail: detail, person: nil, choice: .insert(operators: insert, caretFromEnd: caretFromEnd))
    }

    /// Split the text into tokens (double quotes keep spaces inside, an
    /// unterminated quote runs to the end).
    ///
    /// - Parameter text: The search text.
    /// - Returns: The tokens with UTF-16 ranges, in order.
    static func tokens(in text: String) -> [SearchToken] {
        let units: [UInt16] = Array(text.utf16)
        var tokens: [SearchToken] = []
        var index: Int = 0
        while index < units.count {
            while index < units.count, isSpace(units[index]) {
                index += 1
            }
            guard index < units.count else {
                break
            }
            let start: Int = index
            var quoted: Bool = false
            while index < units.count, quoted || !isSpace(units[index]) {
                if units[index] == 0x22 {
                    quoted.toggle()
                }
                index += 1
            }
            tokens.append(SearchToken(start: start, end: index, text: String(utf16CodeUnits: Array(units[start..<index]), count: index - start)))
        }
        return tokens
    }

    /// Whether a UTF-16 unit separates tokens.
    ///
    /// - Parameter unit: The unit.
    /// - Returns: `true` for a space, tab or line break.
    private static func isSpace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D
    }

    /// The token the caret is in or touches (an empty one at the caret between words).
    ///
    /// - Parameters:
    ///   - text: The search text.
    ///   - caret: The caret, a UTF-16 offset.
    /// - Returns: The token.
    public static func token(in text: String, caret: Int) -> SearchToken {
        let all: [SearchToken] = tokens(in: text)
        if let hit = all.first(where: { $0.start <= caret && caret <= $0.end }) {
            return hit
        }
        return SearchToken(start: caret, end: caret, text: "")
    }

    /// What the token before the caret asks for.
    ///
    /// - Parameters:
    ///   - text: The search text.
    ///   - caret: The caret, a UTF-16 offset.
    /// - Returns: The context.
    public static func context(text: String, caret: Int) -> SearchHintContext {
        let token: SearchToken = token(in: text, caret: caret)
        let typedUnits: Int = max(0, min(caret, token.end) - token.start)
        var typed: Substring = Substring(String(token.text.utf16.prefix(typedUnits)) ?? token.text)
        if typed.hasPrefix("-") {
            typed = typed.dropFirst()
        }
        guard let colon = typed.firstIndex(of: ":") else {
            let prefix: String = typed.lowercased()
            if prefix.isEmpty || operatorRows.contains(where: { matches($0, prefix: prefix) }) {
                return .operators(prefix: prefix)
            }
            return .none
        }
        let name: String = typed[..<colon].lowercased()
        guard valueOperators.contains(name) else {
            return .none
        }
        var partial: Substring = typed[typed.index(after: colon)...]
        if partial.hasPrefix("\"") {
            partial = partial.dropFirst()
        }
        return .value(operator: name, partial: String(partial))
    }

    /// What the field asks for with a selection: as `context(text:caret:)`
    /// at the selection's start, except that a selected people value
    /// (`from:`, `to:`, `cc:`) is the partial value, so its people are
    /// listed (a filter chip's click selects the value to show its list).
    ///
    /// - Parameters:
    ///   - text: The search text.
    ///   - caret: The selection's start, a UTF-16 offset.
    ///   - selectionLength: The selection's length in UTF-16 units (0: a caret).
    /// - Returns: The context.
    public static func context(text: String, caret: Int, selectionLength: Int) -> SearchHintContext {
        let base: SearchHintContext = context(text: text, caret: caret)
        guard selectionLength > 0, case .value(let name, _) = base, ["from", "to", "cc"].contains(name) else {
            return base
        }
        let units: [UInt16] = Array(text.utf16)
        let start: Int = min(caret, units.count)
        let end: Int = min(caret + selectionLength, units.count)
        let selected: String = String(decoding: units[start..<end], as: UTF16.self)
        return .value(operator: name, partial: selected.trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
    }

    /// Whether an operator row inserts an operator starting with a prefix.
    ///
    /// - Parameters:
    ///   - row: The row.
    ///   - prefix: The typed prefix (lower-case, not empty).
    /// - Returns: `true` when one of its operator names starts with it.
    private static func matches(_ row: SearchHintRow, prefix: String) -> Bool {
        guard case .insert(let operators, _) = row.choice else {
            return false
        }
        return operators.contains { $0.contains(":") && $0.hasPrefix(prefix) }
    }

    /// The list for a context, or `nil` when the panel should not show.
    ///
    /// - Parameters:
    ///   - context: The context at the caret.
    ///   - sources: Mailboxes, accounts and suggested people.
    ///   - now: The current time (for the date values).
    ///   - calendar: The user's calendar and time zone.
    ///   - text: The whole search text (an `account:` in it narrows `in:`; the full
    ///     operator list is offered only while it is empty).
    /// - Returns: The list, or `nil` when there are no rows.
    public static func list(
        for context: SearchHintContext, sources: SearchHintSources, now: Date, calendar: Calendar, text: String = ""
    ) -> SearchHintList? {
        let list: SearchHintList?
        switch context {
        case .none:
            list = nil
        case .operators(let prefix):
            if prefix.isEmpty {
                // The whole list is for an empty field only. After other
                // text (a finished filter and a space) nothing is offered,
                // so Enter there runs the search.
                let isEmptyField: Bool = text.allSatisfy(\.isWhitespace)
                list = isEmptyField ? SearchHintList(header: "FILTERS", rows: operatorRows, mode: .operators) : nil
            } else {
                let rows: [SearchHintRow] = operatorRows.filter { matches($0, prefix: prefix) }
                list = SearchHintList(header: "FILTERS", rows: rows, mode: .operators)
            }
        case .value(let name, let partial):
            list = valueList(name, partial: partial, sources: sources, now: now, calendar: calendar, text: text)
        }
        guard let list, !list.rows.isEmpty else {
            return nil
        }
        return list
    }

    /// Values of one operator, filtered by the typed part.
    ///
    /// - Parameters:
    ///   - name: The operator.
    ///   - partial: The typed part of the value.
    ///   - sources: Mailboxes, accounts and people.
    ///   - now: The current time.
    ///   - calendar: The user's calendar.
    ///   - text: The whole search text.
    /// - Returns: The list (possibly without rows).
    private static func valueList(
        _ name: String, partial: String, sources: SearchHintSources, now: Date, calendar: Calendar, text: String
    ) -> SearchHintList? {
        let needle: String = partial.lowercased()
        /// Value rows for plain values, kept when they start with the typed part and differ from it.
        func values(_ items: [(String, String?)], header: String?) -> SearchHintList {
            let rows: [SearchHintRow] = items
                .filter { value, _ in startsWith(value, needle) && value.lowercased() != needle }
                .map { value, detail in SearchHintRow(id: value, chips: [value], detail: detail, person: nil, choice: .value(value)) }
            return SearchHintList(header: header, rows: rows, mode: .values)
        }
        switch name {
        case "from", "to", "cc":
            let rows: [SearchHintRow] = sources.people.map { person in
                SearchHintRow(
                    id: person.email, chips: [], detail: nil,
                    person: SearchHintRow.PersonLine(name: person.name ?? person.email, email: person.email),
                    choice: .value(person.email))
            }
            return SearchHintList(header: "PEOPLE", rows: rows, mode: .values)
        case "after", "before":
            return values(dateValues(now: now, calendar: calendar), header: name.uppercased())
        case "in":
            let scope: [String] = accountFilters(in: text)
            var seen: Set<String> = []
            var names: [(String, String?)] = [("all", nil)]
            for mailbox in sources.mailboxes where scope.isEmpty || scope.contains(where: { mailbox.accountEmail.lowercased().contains($0) }) {
                if seen.insert(mailbox.name).inserted {
                    names.append((mailbox.name, nil))
                }
            }
            return values(names, header: nil)
        case "account":
            return values(sources.accountEmails.map { ($0, nil) }, header: nil)
        case "is":
            return values([("unread", nil), ("read", nil), ("starred", nil)], header: nil)
        case "has":
            return values([("attachment", nil)], header: nil)
        default:
            // Deliberate fallback: `context` only produces the operators above.
            return nil
        }
    }

    /// Whether a value starts with the typed part, or one of its path parts does.
    ///
    /// - Parameters:
    ///   - value: The value.
    ///   - needle: The typed part, lower-case.
    /// - Returns: `true` when it matches.
    private static func startsWith(_ value: String, _ needle: String) -> Bool {
        let lower: String = value.lowercased()
        return needle.isEmpty || lower.hasPrefix(needle) || lower.split(separator: "/").contains { $0.hasPrefix(needle) }
    }

    /// The `account:` values typed in the text, lower-case.
    ///
    /// - Parameter text: The search text.
    /// - Returns: The values.
    private static func accountFilters(in text: String) -> [String] {
        tokens(in: text).compactMap { token in
            let lower: String = token.text.lowercased()
            guard lower.hasPrefix("account:") else {
                return nil
            }
            let value: String = String(lower.dropFirst("account:".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            return value.isEmpty ? nil : value
        }
    }

    /// The Figma "Search, date values" rows for today.
    ///
    /// - Parameters:
    ///   - now: The current time.
    ///   - calendar: The user's calendar.
    /// - Returns: Values and their descriptions.
    static func dateValues(now: Date, calendar: Calendar) -> [(String, String?)] {
        let parts: DateComponents = calendar.dateComponents([.year, .month, .day], from: now)
        let year: Int = parts.year ?? 0
        let month: String = String(format: "%04d-%02d", year, parts.month ?? 0)
        let day: String = String(format: "%@-%02d", month, parts.day ?? 0)
        return [
            ("today", nil), ("yesterday", nil), ("7d", "Last 7 days"), ("30d", "Last 30 days"),
            (month, "A month"), (day, "A day"), (String(format: "%04d", year), "A year"),
        ]
    }

    /// Apply a chosen row to the text: operators are inserted in place of the
    /// typed prefix; values complete the token (quoted when they contain a
    /// space) followed by a space.
    ///
    /// - Parameters:
    ///   - row: The chosen row.
    ///   - text: The search text.
    ///   - caret: The caret, a UTF-16 offset.
    ///   - context: The context the row was listed for.
    /// - Returns: The new text and caret.
    public static func choose(_ row: SearchHintRow, in text: String, caret: Int, context: SearchHintContext) -> SearchEdit {
        let token: SearchToken = token(in: text, caret: caret)
        let units: [UInt16] = Array(text.utf16)
        let before: [UInt16] = Array(units[..<token.start])
        let after: [UInt16] = Array(units[token.end...])
        var insertion: String
        var caretFromEnd: Int = 0
        switch row.choice {
        case .insert(let operators, let fromEnd):
            let prefix: String
            switch context {
            case .operators(let typed):
                prefix = typed
            case .none, .value:
                prefix = ""
            }
            insertion = operators.first { !prefix.isEmpty && $0.hasPrefix(prefix) } ?? operators.first ?? ""
            if token.text.hasPrefix("-") && insertion != "-" {
                insertion = "-" + insertion
            }
            if insertion.hasPrefix(" "), before.last.map(isSpace) ?? true {
                insertion.removeFirst()
            }
            caretFromEnd = fromEnd
        case .value(let value):
            let head: String = token.text.firstIndex(of: ":").map { String(token.text[...$0]) } ?? ""
            let quoted: String = value.contains(" ") ? "\"\(value)\"" : value
            insertion = head + quoted + " "
        }
        let newText: String = String(decoding: before, as: UTF16.self) + insertion + String(decoding: after, as: UTF16.self)
        return SearchEdit(text: newText, caret: before.count + insertion.utf16.count - caretFromEnd)
    }
}

/// The hint panel's state: the list shown, the selected row and whether Esc
/// closed it.
public struct SearchHintPanel: Equatable, Sendable {
    /// A key the panel may take while the search field is edited.
    public enum Key: Equatable, Sendable {
        /// Arrow Up.
        case up
        /// Arrow Down.
        case down
        /// Return.
        case enter
        /// Tab.
        case tab
        /// Escape.
        case escape
    }

    /// What a key press does.
    public enum Outcome: Equatable, Sendable {
        /// Not the panel's key: the field and the window handle it as before.
        case passThrough
        /// The panel used it.
        case handled
        /// Choose the row at this index.
        case choose(Int)
        /// Run the search with the text as typed, now.
        case runSearch
    }

    /// The list, while there is one for the text at the caret.
    public private(set) var list: SearchHintList?
    /// The selected row.
    public private(set) var selected: Int = 0
    /// Esc closed the panel; it stays closed until the text changes.
    public private(set) var isDismissed: Bool = false

    /// A closed panel.
    public init() {}

    /// Whether the panel is on screen.
    public var isOpen: Bool {
        list != nil && !isDismissed
    }

    /// Show a list with its first row selected.
    ///
    /// - Parameter list: The list.
    public mutating func show(_ list: SearchHintList) {
        update(list, textChanged: true)
    }

    /// Follow a new text or caret: a changed text reopens a dismissed panel;
    /// the selection stays on the same row when the rows are unchanged.
    ///
    /// - Parameters:
    ///   - list: The list for the text at the caret, or `nil`.
    ///   - textChanged: Whether the text itself changed.
    public mutating func update(_ list: SearchHintList?, textChanged: Bool) {
        if textChanged {
            isDismissed = false
        }
        if list?.rows != self.list?.rows {
            selected = 0
        }
        self.list = list
    }

    /// Close the panel (the field lost the keyboard).
    public mutating func close() {
        list = nil
        selected = 0
    }

    /// Select a row (the pointer moved over it).
    ///
    /// - Parameter index: The row.
    public mutating func select(_ index: Int) {
        guard let list, list.rows.indices.contains(index) else {
            return
        }
        selected = index
    }

    /// Handle a key press in the search field.
    ///
    /// - Parameter key: The key.
    /// - Returns: What to do.
    public mutating func handle(_ key: Key) -> Outcome {
        guard isOpen, let list else {
            switch key {
            case .enter:
                return .runSearch
            case .up, .down, .tab, .escape:
                return .passThrough
            }
        }
        switch key {
        case .up:
            selected = max(0, selected - 1)
            return .handled
        case .down:
            selected = min(list.rows.count - 1, selected + 1)
            return .handled
        case .escape:
            isDismissed = true
            return .handled
        case .enter:
            // Enter takes the highlighted row in both lists; with the panel
            // closed (Esc, or nothing to complete) it runs the search.
            switch list.mode {
            case .operators, .values:
                return .choose(selected)
            }
        case .tab:
            switch list.mode {
            case .operators:
                return .passThrough
            case .values:
                return .choose(selected)
            }
        }
    }
}

/// The order of search results (the Sort chip's menu).
public enum SearchResultsSort: CaseIterable, Equatable, Sendable {
    /// Best match first.
    case relevance
    /// By date, newest first.
    case newestFirst
    /// By date, oldest first.
    case oldestFirst

    /// The menu title and the chip's value.
    public var title: String {
        switch self {
        case .relevance:
            return "Relevance"
        case .newestFirst:
            return "Newest first"
        case .oldestFirst:
            return "Oldest first"
        }
    }

    /// The core's order.
    public var core: SearchSort {
        switch self {
        case .relevance:
            return .relevance
        case .newestFirst:
            return .newestFirst
        case .oldestFirst:
            return .oldestFirst
        }
    }
}
