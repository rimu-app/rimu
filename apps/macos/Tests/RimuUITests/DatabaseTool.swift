import Foundation

/// SQL on the core's database while the core has it open, for tests.
///
/// It runs in a process of its own. A second copy of SQLite in the test's
/// process would undo the locks of the core's when it closes the file, take
/// itself for the last user of the database and cut off the shared memory the
/// core still reads: the process then dies with a bus error.
enum DatabaseTool {
    /// The SQL was refused, or the program could not run it.
    struct Failure: Error {
        /// What `sqlite3` printed about it.
        let message: String
    }

    /// Run SQL on the database of a data directory.
    ///
    /// - Parameters:
    ///   - sql: The statements.
    ///   - directory: The core's data directory.
    /// - Returns: The rows, their columns joined by "|"; an empty text for NULL.
    /// - Throws: `Failure`, or the error of starting the program.
    @discardableResult
    static func run(_ sql: String, in directory: URL) throws -> [String] {
        let process: Process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [
            "-batch", "-init", "/dev/null", "-bail", "-cmd", ".timeout 5000",
            directory.appendingPathComponent("store/rimu.db").path, sql,
        ]
        let output: Pipe = Pipe()
        let errors: Pipe = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let printed: Data = output.fileHandleForReading.readDataToEndOfFile()
        let complaint: Data = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(message: String(decoding: complaint, as: UTF8.self))
        }
        var rows: [String] = String(decoding: printed, as: UTF8.self).components(separatedBy: "\n")
        rows.removeLast()
        return rows
    }
}
