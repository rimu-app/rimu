import Foundation

/// Keeps a choice about "Search encrypted mail" from the click until the core
/// has stored it. It belongs to one mail store, as the setting does: a launch
/// with another data directory never sees it.
@MainActor
public protocol PendingSearchChoice: AnyObject {
    /// Read the choice.
    ///
    /// - Returns: The choice the core may not have; `nil` when there is none or it cannot be read.
    func load() -> Bool?

    /// Keep a choice in place of the one before.
    ///
    /// - Parameter choice: The choice; `nil` once the core has it.
    func save(_ choice: Bool?)
}

/// Keeps the choice in memory only (tests).
@MainActor
public final class MemoryPendingSearchChoice: PendingSearchChoice {
    /// The choice.
    private var choice: Bool?

    /// Create one without a choice.
    public init() {}

    /// See `PendingSearchChoice.load()`.
    ///
    /// - Returns: The choice.
    public func load() -> Bool? {
        choice
    }

    /// See `PendingSearchChoice.save(_:)`.
    ///
    /// - Parameter choice: The choice.
    public func save(_ choice: Bool?) {
        self.choice = choice
    }
}

/// Keeps the choice in a small file in the data directory. It is not in the
/// database: that can be busy, or refuse the write, when the choice is made.
@MainActor
public final class FilePendingSearchChoice: PendingSearchChoice {
    /// The file's name in the data directory.
    public static let fileName: String = "search-choice"

    /// The file.
    private let url: URL

    /// Create one for a data directory (the file is there only while a choice waits).
    ///
    /// - Parameter directory: The data directory.
    public init(directory: URL) {
        url = directory.appendingPathComponent(Self.fileName, isDirectory: false)
    }

    /// See `PendingSearchChoice.load()`.
    ///
    /// - Returns: The choice in the file; `nil` when it is missing or says something else.
    public func load() -> Bool? {
        switch try? String(contentsOf: url, encoding: .utf8) {
        case "on":
            return true
        case "off":
            return false
        // Deliberate fallback: a file can hold anything.
        default:
            return nil
        }
    }

    /// See `PendingSearchChoice.save(_:)`. A failed write is ignored: the
    /// core is given the choice all the same.
    ///
    /// - Parameter choice: The choice.
    public func save(_ choice: Bool?) {
        guard let choice else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? Data((choice ? "on" : "off").utf8).write(to: url, options: .atomic)
    }
}
