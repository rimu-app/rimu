import Foundation
import RimuCore

/// The two groups of search results by relevance (Figma "Group Best
/// matches" and "Group Similar in meaning" in 10:352).
enum RelevanceGroups {
    /// Word matches, including corrected words and hits found both ways.
    static let bestMatches: String = "Best matches"
    /// Hits found by meaning alone.
    static let similarInMeaning: String = "Similar in meaning"

    /// Split results by relevance into their groups, keeping the order
    /// inside each.
    ///
    /// - Parameter rows: The results, word matches first (as the core sends them).
    /// - Returns: No headings when nothing matched by meaning alone; "Similar
    ///   in meaning" alone when nothing matched the words; otherwise both.
    ///   Empty for no rows.
    static func group(_ rows: [MessageRow]) -> [MessageGroup] {
        let words: [MessageRow] = rows.filter { !$0.meaningOnly }
        let meaning: [MessageRow] = rows.filter(\.meaningOnly)
        guard let firstMeaning = meaning.first else {
            return words.first.map { [MessageGroup(title: nil, rows: words, id: $0.id)] } ?? []
        }
        var groups: [MessageGroup] = []
        if let firstWord = words.first {
            groups.append(MessageGroup(title: bestMatches, rows: words, id: firstWord.id))
        }
        groups.append(MessageGroup(title: similarInMeaning, rows: meaning, id: firstMeaning.id))
        return groups
    }
}

extension MessageGroup {
    /// The groups a list shows: relevance groups for results by relevance,
    /// day groups (or one plain group) otherwise; Snoozed, which is in
    /// order of return, has no day headings.
    ///
    /// - Parameters:
    ///   - rows: The list rows.
    ///   - source: What the list shows.
    ///   - byDay: Whether day headings are on (Settings › Appearance).
    ///   - now: The current time.
    /// - Returns: The groups in order.
    static func forList(_ rows: [MessageRow], source: ListSource, byDay: Bool, now: Date = Date()) -> [MessageGroup] {
        switch source {
        case .search(_, let sort):
            switch sort {
            case .relevance:
                return RelevanceGroups.group(rows)
            case .newestFirst, .oldestFirst:
                return group(rows, now: now, byDay: byDay)
            }
        case .smart(let kind):
            switch kind {
            case .snoozed:
                // In order of return, not of date: day headings would repeat and mislead.
                return group(rows, now: now, byDay: false)
            case .allInboxes, .starred, .drafts, .sent, .archive, .spam, .trash:
                return group(rows, now: now, byDay: byDay)
            }
        case .mailbox, .mailboxes, .outbox, .none:
            return group(rows, now: now, byDay: byDay)
        }
    }
}
