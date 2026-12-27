import RimuCore

/// One read of a search, held against the results that are listed.
///
/// The two differ. A listed result stays though the search does not find it
/// any more (under `is:unread` a message that was opened), and mail that
/// arrived ranks among the listed ones. So how many rows are listed does not
/// say how far the search was read; the rows found say it. Nor does the order
/// say what became of a listed row: the ranks change with the mail. Whether
/// one is still found is known when it is among the rows read, or when every result was read.
struct SearchRead {
    /// The rows found, without a gap, in the order of the results.
    let rows: [MessageRow]
    /// How many results are before them.
    let offset: Int
    /// Whether there are none after them.
    let reachesEnd: Bool

    /// Whether these rows go on from the listed ones: they begin with a listed
    /// one, so that nothing after it is left out, and there is something new.
    ///
    /// - Parameter listed: The rows listed.
    /// - Returns: `false` when the search has to be read from further up.
    func goesOn(from listed: [MessageRow]) -> Bool {
        let known: Set<UInt64> = Set(listed.map(\.id))
        guard let first = rows.first, known.contains(first.id) else {
            return false
        }
        return rows.contains { !known.contains($0.id) }
    }

    /// Whether one of the listed rows is among these.
    ///
    /// - Parameter listed: The rows listed.
    /// - Returns: `false` when all of them are further down or not found any more.
    func finds(anyOf listed: [MessageRow]) -> Bool {
        let known: Set<UInt64> = Set(listed.map(\.id))
        return rows.contains { known.contains($0.id) }
    }

    /// The listed rows with the new ones: before the listed row that follows
    /// them in the results, and at the end when none does. A listed one that
    /// was read again keeps its place and is what it is now: a command has
    /// to go to the mailbox its message is in.
    ///
    /// - Parameter listed: The rows listed.
    /// - Returns: All of them, each once.
    func merged(into listed: [MessageRow]) -> [MessageRow] {
        let known: Set<UInt64> = Set(listed.map(\.id))
        var before: [UInt64: [MessageRow]] = [:]
        var current: [UInt64: MessageRow] = [:]
        var new: [MessageRow] = []
        for row in rows {
            if known.contains(row.id) {
                before[row.id] = new
                current[row.id] = row
                new = []
            } else {
                new.append(row)
            }
        }
        return listed.flatMap { row in (before[row.id] ?? []) + [current[row.id].map(row.updated(to:)) ?? row] } + new
    }

    /// Whether these are all the results.
    var isWhole: Bool {
        offset == 0 && reachesEnd
    }

    /// The listed rows that the search does not find any more. Only all the
    /// results say it: a row that is not among some of them can be anywhere else.
    ///
    /// - Parameter listed: The rows listed.
    /// - Returns: Their ids; empty when these are not all the results.
    func gone(from listed: [MessageRow]) -> Set<UInt64> {
        isWhole ? Set(listed.map(\.id)).subtracting(rows.map(\.id)) : []
    }

    /// How many listed rows the search does not find any more, as far as it
    /// was read. That is exact when these are all the results, and else
    /// taken from their places: near enough for the number shown.
    ///
    /// - Parameter listed: The rows listed.
    /// - Returns: Their number, which the search leaves out of its total.
    func keptCount(in listed: [MessageRow]) -> Int {
        let places: [UInt64: Int] = Dictionary(uniqueKeysWithValues: listed.enumerated().map { ($1.id, $0) })
        let read: ArraySlice<MessageRow> =
            reachesEnd ? rows[...] : rows[..<(rows.lastIndex { places[$0.id] != nil }.map { $0 + 1 } ?? 0)]
        let listedSoFar: Int = reachesEnd ? listed.count : read.last.flatMap { places[$0.id] }.map { $0 + 1 } ?? 0
        let unlisted: Int = read.count { places[$0.id] == nil }
        return max(0, listedSoFar - (offset + read.count - unlisted))
    }
}

extension MessageRow {
    /// This search result as it was read again.
    ///
    /// - Parameter current: The same message, read later.
    /// - Returns: That row, with the excerpt of this one when it has none.
    func updated(to current: MessageRow) -> MessageRow {
        guard current.snippet.isEmpty else {
            return current
        }
        var row: MessageRow = current
        row.snippet = snippet
        row.meaningOnly = meaningOnly
        return row
    }
}
