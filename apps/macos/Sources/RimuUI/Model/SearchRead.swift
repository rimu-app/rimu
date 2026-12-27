import RimuCore

/// One read of a search, held against the results that are listed.
///
/// The two differ. A listed result stays though the search does not find it
/// any more (under `is:unread` a message that was opened), and mail that
/// arrived ranks among the listed ones. So how many rows are listed does not
/// say how far the search was read; the rows found say it. The listed rows
/// are in the order of the results, with those not found any more in between.
struct SearchRead {
    /// The rows found, without a gap, in the order of the results.
    let rows: [MessageRow]
    /// How many results are before them.
    let offset: Int
    /// Whether there are none after them.
    let reachesEnd: Bool

    /// Whether these rows go on from the listed ones: they begin with a listed
    /// one, so that nothing after it is left out, and there is something new or nothing more.
    ///
    /// - Parameter listed: The rows listed.
    /// - Returns: `false` when the search has to be read from further up.
    func goesOn(from listed: [MessageRow]) -> Bool {
        let known: Set<UInt64> = Set(listed.map(\.id))
        guard let first = rows.first, known.contains(first.id) else {
            return false
        }
        return reachesEnd || rows.contains { !known.contains($0.id) }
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
    /// them in the results, and at the end when none does.
    ///
    /// - Parameter listed: The rows listed.
    /// - Returns: All of them, each once; the listed ones as they are.
    func merged(into listed: [MessageRow]) -> [MessageRow] {
        let known: Set<UInt64> = Set(listed.map(\.id))
        var before: [UInt64: [MessageRow]] = [:]
        var new: [MessageRow] = []
        for row in rows {
            if known.contains(row.id) {
                before[row.id] = new
                new = []
            } else {
                new.append(row)
            }
        }
        return listed.flatMap { (before[$0.id] ?? []) + [$0] } + new
    }

    /// The listed rows that the search surely does not find any more. One that
    /// is not among these rows may be further down, moved there by mail that
    /// arrived, unless a row listed after it is.
    ///
    /// - Parameter listed: The rows listed; this was read from the first result on.
    /// - Returns: Their ids.
    func gone(from listed: [MessageRow]) -> Set<UInt64> {
        let found: Set<UInt64> = Set(rows.map(\.id))
        let end: Int = reachesEnd ? listed.count : listed.lastIndex { found.contains($0.id) } ?? 0
        return Set(listed[..<end].map(\.id)).subtracting(found)
    }

    /// Whether it is known of some listed rows if they are still found.
    ///
    /// - Parameters:
    ///   - ids: The rows; those not listed do not count.
    ///   - listed: The rows listed; this was read from the first result on.
    /// - Returns: `false` when one of them may be further down.
    func settles(_ ids: Set<UInt64>, in listed: [MessageRow]) -> Bool {
        ids.intersection(listed.map(\.id)).subtracting(rows.map(\.id)).isSubset(of: gone(from: listed))
    }

    /// How many listed rows the search does not find any more, as far as it was read.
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
