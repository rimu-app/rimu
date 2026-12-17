import Foundation
import RimuCore

/// Where the Activity footer's statistics are remembered between launches,
/// so the footer shows them at once while the size on disk is measured
/// again. Both calls may block (call them off the main thread).
public protocol StorageStatsMemory: AnyObject, Sendable {
    /// Read the remembered statistics.
    ///
    /// - Returns: The last saved statistics, or `nil` when none were saved or they cannot be read.
    func load() -> StorageStats?

    /// Remember statistics, replacing the earlier ones.
    ///
    /// - Parameter stats: The statistics just measured.
    func save(_ stats: StorageStats)
}

/// Remembers the statistics in memory only (tests, snapshots).
public final class MemoryStorageStatsMemory: StorageStatsMemory, @unchecked Sendable {
    /// Guards `stats`.
    private let lock: NSLock = NSLock()
    /// The remembered statistics.
    private var stats: StorageStats?

    /// Create a memory.
    ///
    /// - Parameter stats: Statistics already remembered.
    public init(stats: StorageStats? = nil) {
        self.stats = stats
    }

    /// See `StorageStatsMemory.load()`.
    ///
    /// - Returns: The remembered statistics.
    public func load() -> StorageStats? {
        lock.withLock { stats }
    }

    /// See `StorageStatsMemory.save(_:)`.
    ///
    /// - Parameter stats: The statistics.
    public func save(_ stats: StorageStats) {
        lock.withLock { self.stats = stats }
    }
}

/// Remembers the statistics as JSON in `storage-stats.json` in the data
/// directory, so each data directory has its own.
public final class FileStorageStatsMemory: StorageStatsMemory, @unchecked Sendable {
    /// The file's name in the data directory.
    public static let fileName: String = "storage-stats.json"

    /// The file's contents.
    private struct Stored: Codable {
        /// Messages stored.
        let messages: UInt64
        /// Messages waiting for the search index.
        let unindexed: UInt64
        /// Bytes on disk.
        let bytes: UInt64
    }

    /// The file.
    private let url: URL
    /// Serialises reads and writes.
    private let lock: NSLock = NSLock()

    /// Create a memory in a directory (the file is created on the first save).
    ///
    /// - Parameter directory: The data directory.
    public init(directory: URL) {
        self.url = directory.appendingPathComponent(Self.fileName, isDirectory: false)
    }

    /// See `StorageStatsMemory.load()`.
    ///
    /// - Returns: The statistics in the file, or `nil` when it is missing or damaged.
    public func load() -> StorageStats? {
        lock.withLock {
            guard let data = try? Data(contentsOf: url), let stored = try? JSONDecoder().decode(Stored.self, from: data)
            else {
                return nil
            }
            return StorageStats(messages: stored.messages, unindexed: stored.unindexed, bytes: stored.bytes)
        }
    }

    /// See `StorageStatsMemory.save(_:)`. A failed write is ignored: the
    /// footer then starts from the count alone at the next launch.
    ///
    /// - Parameter stats: The statistics.
    public func save(_ stats: StorageStats) {
        lock.withLock {
            let stored: Stored = Stored(messages: stats.messages, unindexed: stats.unindexed, bytes: stats.bytes)
            if let data = try? JSONEncoder().encode(stored) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}
