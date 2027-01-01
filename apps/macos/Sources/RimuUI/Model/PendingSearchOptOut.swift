import Foundation

/// Notes that "Search encrypted mail" was turned off, from the click until
/// the core has stored that. The note belongs to one mail store, as the
/// setting does: a launch with another data directory never sees it. Only
/// turning it off is noted, so a note that outlived its choice can never turn
/// the search on.
@MainActor
public protocol PendingSearchOptOut: AnyObject {
    /// Whether the core may not have stored yet that the search is off.
    var isNoted: Bool { get }

    /// Make the note.
    ///
    /// - Throws: When it cannot be written.
    func note() throws

    /// Take the note back: the core has the choice, or the search was turned on.
    ///
    /// - Throws: When the note is still there.
    func clear() throws
}

/// Keeps the note in memory only (tests).
@MainActor
public final class MemoryPendingSearchOptOut: PendingSearchOptOut {
    /// See `PendingSearchOptOut.isNoted`.
    public private(set) var isNoted: Bool = false

    /// Create one without a note.
    public init() {}

    /// See `PendingSearchOptOut.note()`.
    public func note() throws {
        isNoted = true
    }

    /// See `PendingSearchOptOut.clear()`.
    public func clear() throws {
        isNoted = false
    }
}

/// Keeps the note as a small file in the data directory. It is not in the
/// database: that can be busy, or refuse the write, when the choice is made.
@MainActor
public final class FilePendingSearchOptOut: PendingSearchOptOut {
    /// The file's name in the data directory.
    public static let fileName: String = "search-opt-out"
    /// What the file says; an empty one says nothing.
    private static let text: Data = Data("off\n".utf8)

    /// The file.
    private let url: URL

    /// Create one for a data directory (the file is there only while a choice waits).
    ///
    /// - Parameter directory: The data directory.
    public init(directory: URL) {
        url = directory.appendingPathComponent(Self.fileName, isDirectory: false)
    }

    /// See `PendingSearchOptOut.isNoted`.
    public var isNoted: Bool {
        (try? Data(contentsOf: url)) == Self.text
    }

    /// See `PendingSearchOptOut.note()`. A file that is there is written in
    /// place, which works also when the folder takes no new one.
    public func note() throws {
        try Self.text.write(to: url)
    }

    /// See `PendingSearchOptOut.clear()`. A file that cannot be removed is emptied.
    public func clear() throws {
        guard isNoted else {
            return
        }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            try Data().write(to: url)
        }
    }
}
