import XCTest

/// `scripts/gen_icons.py`: the checked-in `Icon.swift` is what it writes.
final class IconGeneratorTests: XCTestCase {
    /// The apps/macos folder.
    private let app: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    /// A folder for the generated file.
    private var folder: URL = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    /// Run the generator.
    ///
    /// - Parameters:
    ///   - source: The icon dump.
    ///   - target: The Swift file to write.
    /// - Returns: Its exit status.
    /// - Throws: When Python cannot be started.
    private func generate(from source: URL, to target: URL) throws -> Int32 {
        let process: Process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", app.appendingPathComponent("scripts/gen_icons.py").path, source.path, target.path]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// The icon dump holds every icon of the checked-in file, to the byte.
    func testTheCheckedInFileIsTheGeneratorsOutput() throws {
        let target: URL = folder.appendingPathComponent("Icon.swift")
        XCTAssertEqual(try generate(from: app.appendingPathComponent("scripts/icons.json"), to: target), 0)
        XCTAssertEqual(
            try String(contentsOf: target, encoding: .utf8),
            try String(contentsOf: app.appendingPathComponent("Sources/RimuUI/Design/Icons/Icon.swift"), encoding: .utf8))
    }

    /// A dump it cannot use leaves the old file, and nothing beside it.
    func testAFailureLeavesTheOldFile() throws {
        let target: URL = folder.appendingPathComponent("Icon.swift")
        let source: URL = folder.appendingPathComponent("icons.json")
        try Data("old".utf8).write(to: target)
        try Data(#"[{"n": "search", "v": []}]"#.utf8).write(to: source)
        XCTAssertNotEqual(try generate(from: source, to: target), 0)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "old")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["Icon.swift", "icons.json"])
    }
}
