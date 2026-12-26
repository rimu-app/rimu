import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Writing the file chosen in a save panel, beside which the App Sandbox
/// lets nothing be written.
final class ChosenFileTests: XCTestCase {
    /// The folder of the test's files.
    private var folder: URL!

    /// Create the folder.
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-chosen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Remove the folder, which a test may have closed for writing.
    override func tearDownWithError() throws {
        try setMode(0o700)
        try FileManager.default.removeItem(at: folder)
    }

    /// Set the permissions of the test's folder.
    ///
    /// - Parameter mode: The permission bits.
    private func setMode(_ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path)
    }

    /// The names in the test's folder, hidden ones too.
    ///
    /// - Returns: The names, sorted.
    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    /// The file is prepared beside its place where that is allowed, else in
    /// the system's folder for replacing it.
    func testStagingFolder() throws {
        let destination: URL = folder.appendingPathComponent("out.pdf")
        let beside: URL = try ChosenFile.stagingFolder(for: destination)
        XCTAssertEqual(beside.deletingLastPathComponent().path, folder.path)
        try FileManager.default.removeItem(at: beside)

        try setMode(0o500)
        let elsewhere: URL = try ChosenFile.stagingFolder(for: destination)
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        XCTAssertNotEqual(elsewhere.deletingLastPathComponent().path, folder.path)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
        XCTAssertEqual(try names(), [])
    }

    /// From the system's folder too, a new file and a replaced one arrive
    /// marked as downloaded, with nothing left behind.
    func testSaveMarkedFromTheReplacementFolder() throws {
        let session: AttachmentSession = AttachmentSession(base: folder.appendingPathComponent("session"))
        let destination: URL = folder.appendingPathComponent("out.pdf")
        for text in ["first", "second"] {
            var staging: URL?
            try session.saveMarked(Data(text.utf8), to: destination) { file in
                let made: URL = try ChosenFile.replacementFolder(for: file)
                staging = made
                return made
            }
            XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), text)
            XCTAssertTrue(session.quarantine.isMarked(destination))
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(staging).path))
        }
        XCTAssertEqual(try names().filter { $0 != "session" }, ["out.pdf"])
    }

    /// Replacing makes a file or takes the place of one, and keeps the new
    /// file's own permissions.
    func testReplace() throws {
        let destination: URL = folder.appendingPathComponent("mine.rimubackup")
        for text in ["first", "second"] {
            let count: Int = try ChosenFile.replace(destination) { file in
                XCTAssertNotEqual(file.deletingLastPathComponent().path, folder.path)
                try Data(text.utf8).write(to: file)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                return text.count
            }
            XCTAssertEqual(count, text.count)
            XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), text)
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: destination.path)[.posixPermissions] as? Int, 0o600)
            // The next file replaces one that others can read.
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.path)
        }
        XCTAssertEqual(try names(), ["mine.rimubackup"])
    }

    /// A file that cannot be written leaves the one that was there.
    func testFailedReplaceKeepsTheOldFile() throws {
        let destination: URL = folder.appendingPathComponent("mine.rimubackup")
        try Data("old".utf8).write(to: destination)
        XCTAssertThrowsError(
            try ChosenFile.replace(destination) { file in
                try Data("half".utf8).write(to: file)
                throw CocoaError(.fileWriteOutOfSpace)
            })
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "old")
        XCTAssertEqual(try names(), ["mine.rimubackup"])
    }

    /// A backup to a folder closed for writing fails as one without permission, not as another failure.
    func testBackupWithoutPermission() throws {
        let service: RimuMailService = try RimuMailService.open(
            dataDirectory: folder.appendingPathComponent("data"), semantic: false)
        _ = try service.saveTemplate(id: nil, name: "Thanks", subject: "", markdown: "Many thanks", files: [])
        let closed: URL = folder.appendingPathComponent("closed", isDirectory: true)
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o500])
        XCTAssertThrowsError(try service.exportBackup(to: closed.appendingPathComponent("mine.rimubackup").path)) { error in
            guard case .NoPermission? = error as? BackupFailure else {
                return XCTFail("\(error)")
            }
        }
    }
}
