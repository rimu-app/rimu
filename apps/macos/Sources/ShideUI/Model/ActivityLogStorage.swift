import Foundation

/// Where the Activity log is kept between launches. Entries are stored
/// oldest first. `load` may block (call it off the main thread); `append`
/// and `replace` return at once and write in the background, in order.
public protocol ActivityLogStorage: AnyObject, Sendable {
    /// Read every stored entry.
    ///
    /// - Returns: The entries, oldest first; damaged ones are skipped.
    func load() -> [ActivityEntry]

    /// Add one entry at the end.
    ///
    /// - Parameter entry: The entry.
    func append(_ entry: ActivityEntry)

    /// Store exactly these entries (after old ones were dropped).
    ///
    /// - Parameter entries: The entries, oldest first.
    func replace(with entries: [ActivityEntry])
}

/// Keeps the log in memory only (tests, snapshots).
public final class MemoryActivityLogStorage: ActivityLogStorage, @unchecked Sendable {
    /// Guards `entries`.
    private let lock: NSLock = NSLock()
    /// The stored entries, oldest first.
    private var entries: [ActivityEntry]

    /// Create a storage.
    ///
    /// - Parameter entries: Entries already stored, oldest first.
    public init(entries: [ActivityEntry] = []) {
        self.entries = entries
    }

    /// The stored entries, oldest first.
    public var stored: [ActivityEntry] {
        lock.withLock { entries }
    }

    /// See `ActivityLogStorage.load()`.
    ///
    /// - Returns: The entries, oldest first.
    public func load() -> [ActivityEntry] {
        stored
    }

    /// See `ActivityLogStorage.append(_:)`.
    ///
    /// - Parameter entry: The entry.
    public func append(_ entry: ActivityEntry) {
        lock.withLock { entries.append(entry) }
    }

    /// See `ActivityLogStorage.replace(with:)`.
    ///
    /// - Parameter entries: The entries, oldest first.
    public func replace(with entries: [ActivityEntry]) {
        lock.withLock { self.entries = entries }
    }
}

/// Keeps the log as JSON Lines in `activity.log` in the data directory,
/// one entry per line, written on a serial background queue.
public final class FileActivityLogStorage: ActivityLogStorage, @unchecked Sendable {
    /// The file's name in the data directory.
    public static let fileName: String = "activity.log"

    /// The file.
    private let url: URL
    /// Serialises writes, off the main thread.
    private let queue: DispatchQueue = DispatchQueue(label: "shide.activity-log", qos: .utility)

    /// Create a storage in a directory (the file is created on the first write).
    ///
    /// - Parameter directory: The data directory.
    public init(directory: URL) {
        self.url = directory.appendingPathComponent(Self.fileName, isDirectory: false)
    }

    /// See `ActivityLogStorage.load()`: waits for pending writes, then reads.
    ///
    /// - Returns: The entries, oldest first; lines that do not decode are skipped.
    public func load() -> [ActivityEntry] {
        queue.sync {
            guard let data = try? Data(contentsOf: url) else {
                return []
            }
            let decoder: JSONDecoder = Self.decoder()
            return data.split(separator: UInt8(ascii: "\n")).compactMap { line in
                try? decoder.decode(ActivityEntry.self, from: Data(line))
            }
        }
    }

    /// See `ActivityLogStorage.append(_:)`.
    ///
    /// - Parameter entry: The entry.
    public func append(_ entry: ActivityEntry) {
        let url: URL = self.url
        queue.async {
            guard let line = Self.line(for: entry) else {
                return
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: line)
            } else {
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? line.write(to: url, options: .atomic)
            }
        }
    }

    /// See `ActivityLogStorage.replace(with:)`.
    ///
    /// - Parameter entries: The entries, oldest first.
    public func replace(with entries: [ActivityEntry]) {
        let url: URL = self.url
        queue.async {
            var data: Data = Data()
            for entry in entries {
                if let line = Self.line(for: entry) {
                    data.append(line)
                }
            }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Wait until every pending write is on disk (tests).
    public func flush() {
        queue.sync {}
    }

    /// One JSON line with its newline.
    ///
    /// - Parameter entry: The entry.
    /// - Returns: The bytes, or `nil` when encoding fails.
    private static func line(for entry: ActivityEntry) -> Data? {
        let encoder: JSONEncoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard var data = try? encoder.encode(entry) else {
            return nil
        }
        data.append(UInt8(ascii: "\n"))
        return data
    }

    /// The decoder matching `line(for:)`.
    ///
    /// - Returns: The decoder.
    private static func decoder() -> JSONDecoder {
        let decoder: JSONDecoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
