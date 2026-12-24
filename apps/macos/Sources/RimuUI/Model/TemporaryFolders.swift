import Foundation

/// The app's own folders under the temporary folder, for files handed to
/// other apps (attachments for Quick Look and Open, invitations for the
/// calendar). A folder carries the process that made it in its name, so one
/// left behind, by a crash say, is found and removed at the next launch
/// while another running copy of the app keeps its files.
enum TemporaryFolders {
    /// What a folder holds, as its name starts.
    enum Kind: String, CaseIterable, Sendable {
        /// Attachments written for Quick Look and Open.
        case attachments = "rimu-attachments"
        /// Invitations handed to the calendar.
        case invite = "rimu-invite"
    }

    /// How old a folder without a process in its name must be to count as
    /// left behind: earlier versions named them so, and one may be running.
    static let unnamedAge: TimeInterval = 24 * 60 * 60

    /// The address of a new folder; it is not created.
    ///
    /// - Parameters:
    ///   - kind: What it is for.
    ///   - base: The temporary folder.
    /// - Returns: "<kind>-<process>-<random>" in `base`.
    static func new(_ kind: Kind, in base: URL) -> URL {
        let process: Int32 = ProcessInfo.processInfo.processIdentifier
        return base.appendingPathComponent("\(kind.rawValue)-\(process)-\(UUID().uuidString)", isDirectory: true)
    }

    /// Remove the folders whose process is gone (blocking; call off the main thread).
    ///
    /// - Parameters:
    ///   - base: The temporary folder.
    ///   - now: The time, for folders without a process in their name.
    ///   - isRunning: Whether a process runs.
    static func removeLeftBehind(
        in base: URL = FileManager.default.temporaryDirectory, now: Date = Date(),
        isRunning: (Int32) -> Bool = TemporaryFolders.isRunning
    ) {
        let folders: [URL] =
            (try? FileManager.default.contentsOfDirectory(
                at: base, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey])) ?? []
        for folder in folders {
            let values: URLResourceValues? = try? folder.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
            guard values?.isDirectory == true, let owner = owner(of: folder.lastPathComponent) else {
                continue
            }
            let isLeft: Bool
            switch owner {
            case .process(let process):
                isLeft = !isRunning(process)
            case .unnamed:
                isLeft = values?.contentModificationDate.map { now.timeIntervalSince($0) > unnamedAge } ?? false
            }
            if isLeft {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    /// Who made a folder.
    enum Owner: Equatable {
        /// The process in its name.
        case process(Int32)
        /// A version of the app that did not name the process.
        case unnamed
    }

    /// Who made a folder of the app, by its name.
    ///
    /// - Parameter name: The folder's name.
    /// - Returns: The owner, or `nil` for a folder that is not the app's.
    static func owner(of name: String) -> Owner? {
        for kind in Kind.allCases where name.hasPrefix(kind.rawValue + "-") {
            let rest: Substring = name.dropFirst(kind.rawValue.count + 1)
            if UUID(uuidString: String(rest)) != nil {
                return .unnamed
            }
            let parts: [Substring] = rest.split(separator: "-", maxSplits: 1)
            if parts.count == 2, let process = Int32(parts[0]), process > 0, UUID(uuidString: String(parts[1])) != nil {
                return .process(process)
            }
        }
        return nil
    }

    /// Whether a process runs, also one of another user.
    ///
    /// - Parameter process: Its number.
    /// - Returns: `false` only when there is none.
    static func isRunning(_ process: Int32) -> Bool {
        kill(process, 0) == 0 || errno != ESRCH
    }
}
