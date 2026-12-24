import XCTest

@testable import RimuUI

/// Folders left in the temporary folder by a process that is gone are
/// removed at launch, and nothing else is.
final class TemporaryFoldersTests: XCTestCase {
    /// The folder standing in for the temporary folder.
    private var base: URL = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: base)
    }

    /// Make a folder with a file in it.
    ///
    /// - Parameters:
    ///   - name: Its name.
    ///   - age: How long ago it was changed, in seconds.
    /// - Returns: The folder.
    @discardableResult
    private func folder(_ name: String, age: TimeInterval = 0) throws -> URL {
        let folder: URL = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: folder.appendingPathComponent("offer.pdf"))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: folder.path)
        return folder
    }

    func testFoldersOfAProcessThatIsGoneAreRemoved() throws {
        let id: String = UUID().uuidString
        let day: TimeInterval = 24 * 60 * 60
        for kind in TemporaryFolders.Kind.allCases {
            try folder("\(kind.rawValue)-41-\(id)")
            try folder("\(kind.rawValue)-42-\(id)", age: 9 * day)
            try folder("\(kind.rawValue)-\(id)", age: 2 * day)
        }
        let recent: String = "rimu-attachments-\(UUID().uuidString)"
        try folder(recent, age: 60)
        try folder("rimu-themes-\(id)", age: 9 * day)
        try folder("rimu-attachments-mine", age: 9 * day)
        TemporaryFolders.removeLeftBehind(in: base, isRunning: { $0 == 42 })
        let left: Set<String> = Set(try FileManager.default.contentsOfDirectory(atPath: base.path))
        XCTAssertEqual(
            left,
            ["rimu-attachments-42-\(id)", "rimu-invite-42-\(id)", recent, "rimu-themes-\(id)", "rimu-attachments-mine"])
    }

    func testANewFolderBelongsToThisProcess() {
        for kind in TemporaryFolders.Kind.allCases {
            let folder: URL = TemporaryFolders.new(kind, in: base)
            let process: Int32 = ProcessInfo.processInfo.processIdentifier
            XCTAssertEqual(TemporaryFolders.owner(of: folder.lastPathComponent), .process(process))
            XCTAssertTrue(TemporaryFolders.isRunning(process))
        }
    }
}
