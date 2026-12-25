import Foundation
import Observation
import RimuCore

/// What a palette entry does.
public enum PaletteAction: Equatable, Sendable {
    /// Run a command.
    case command(MailCommand)
    /// Show a sidebar row.
    case goTo(SidebarSelection)
    /// Mark everything in the shown mailbox read.
    case markAllRead(MailboxScope)
    /// Ask to empty the shown Trash.
    case emptyTrash(MailboxScope)
    /// List the templates in the palette ("Insert Template…").
    case listTemplates
    /// Insert a template, as the palette shows it, into the text being
    /// written.
    case insertTemplate(TemplateInfo)
}

/// The palette's sections, in order (after the Figma "Command palette").
public enum PaletteSection: String, CaseIterable, Sendable {
    /// Commands.
    case actions = "Actions"
    /// Mailboxes, accounts and folders.
    case goTo = "Go to"
    /// App-level entries (adding an account).
    case settings = "Settings"
}

/// One palette row.
public struct PaletteEntry: Equatable, Identifiable, Sendable {
    /// Stable id.
    public let id: String
    /// The label the filter matches.
    public let title: String
    /// The icon.
    public let icon: Icon
    /// The shortcut keycap text, if any.
    public let shortcut: String?
    /// The section.
    public let section: PaletteSection
    /// What it does.
    public let action: PaletteAction
    /// Why it cannot run now; `nil` when it can.
    public let disabledReason: String?
}

/// The command palette (`⌘K`): a fuzzy-filtered list of entries.
@MainActor
@Observable
public final class PaletteModel {
    /// Whether the palette shows.
    public private(set) var isOpen: Bool = false
    /// The filter text.
    public var query: String = "" { didSet { if query != oldValue { highlighted = 0 } } }
    /// The highlighted row in `results`.
    public private(set) var highlighted: Int = 0
    /// Every entry for the current context.
    public private(set) var entries: [PaletteEntry] = []
    /// "Actions for “subject”" when a message is open.
    public private(set) var context: String?
    /// Counts the times the palette was opened, to tell whether that
    /// happened while something was read for it.
    @ObservationIgnored private(set) var openings: Int = 0

    /// Create a closed palette.
    public init() {}

    /// The entries matching the query, best first (all in order when empty).
    public var results: [PaletteEntry] {
        PaletteMatcher.rank(entries, query: query)
    }

    /// The highlighted entry.
    public var selected: PaletteEntry? {
        let list: [PaletteEntry] = results
        return list.indices.contains(highlighted) ? list[highlighted] : nil
    }

    /// Open with fresh entries.
    ///
    /// - Parameters:
    ///   - entries: The entries for the current context.
    ///   - context: The context line, if any.
    public func open(entries: [PaletteEntry], context: String?) {
        openings += 1
        self.entries = entries
        self.context = context
        query = ""
        highlighted = 0
        isOpen = true
    }

    /// Close and clear.
    public func close() {
        isOpen = false
        query = ""
        entries = []
    }

    /// Drop entries that can no longer be run (a "Go to" whose mailbox went
    /// away), keeping the highlight on the same entry when it stays (else on the first).
    ///
    /// - Parameter isGone: Whether an entry is to go.
    public func removeEntries(where isGone: (PaletteEntry) -> Bool) {
        let highlightedID: String? = selected?.id
        let kept: [PaletteEntry] = entries.filter { !isGone($0) }
        guard kept.count != entries.count else {
            return
        }
        entries = kept
        highlighted = highlightedID.flatMap { id in results.firstIndex { $0.id == id } } ?? 0
    }

    /// Move the highlight, clamped to the results.
    ///
    /// - Parameter delta: Steps; positive moves down.
    public func move(by delta: Int) {
        let count: Int = results.count
        guard count > 0 else {
            return
        }
        highlighted = min(max(highlighted + delta, 0), count - 1)
    }

    /// Highlight a row (pointer hover).
    ///
    /// - Parameter index: Its position in `results`.
    public func highlight(_ index: Int) {
        if results.indices.contains(index) {
            highlighted = index
        }
    }
}

/// Fuzzy matching for the palette: the query's letters must appear in order
/// in the title (case-insensitive). Matches score higher for a prefix of the
/// title, for letters at word starts and for consecutive letters, lower for
/// gaps. Ties keep the original order (sections, then list order).
public enum PaletteMatcher {
    /// Score a title, or `nil` when it does not match.
    ///
    /// - Parameters:
    ///   - query: The filter (spaces ignored).
    ///   - title: The entry's title.
    /// - Returns: The score; higher is better.
    public static func score(_ query: String, in title: String) -> Int? {
        let needle: [Character] = Array(query.lowercased().filter { !$0.isWhitespace })
        guard !needle.isEmpty else {
            return 0
        }
        let haystack: [Character] = Array(title.lowercased())
        var score: Int = title.lowercased().hasPrefix(query.lowercased()) ? 40 : 0
        var position: Int = 0
        var previous: Int = -2
        for letter in needle {
            guard let found = haystack[position...].firstIndex(of: letter) else {
                return nil
            }
            let atWordStart: Bool = found == 0 || !haystack[found - 1].isLetter
            score += atWordStart ? 10 : 1
            score += found == previous + 1 ? 5 : -min(found - position, 5)
            previous = found
            position = found + 1
        }
        return score
    }

    /// Filter and rank entries.
    ///
    /// - Parameters:
    ///   - entries: The entries in their natural order.
    ///   - query: The filter.
    /// - Returns: The matches, best first; available entries before disabled ones on equal score.
    public static func rank(_ entries: [PaletteEntry], query: String) -> [PaletteEntry] {
        let scored: [(entry: PaletteEntry, score: Int, order: Int)] = entries.enumerated().compactMap { index, entry in
            score(query, in: entry.title).map { (entry, $0, index) }
        }
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            return scored.map(\.entry)
        }
        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let lhsEnabled: Bool = lhs.entry.disabledReason == nil
            let rhsEnabled: Bool = rhs.entry.disabledReason == nil
            if lhsEnabled != rhsEnabled { return lhsEnabled }
            return lhs.order < rhs.order
        }.map(\.entry)
    }
}
