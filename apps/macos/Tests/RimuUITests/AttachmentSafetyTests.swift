import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Attachment names that hide a risky extension behind invisible characters,
/// and the quarantine mark every written attachment must carry.
@MainActor
final class AttachmentSafetyTests: XCTestCase {
    /// A quarantine that fails the way a volume might.
    private struct BrokenQuarantine: FileQuarantine {
        /// Whether setting the mark throws (else it "succeeds" without effect).
        let markThrows: Bool

        /// Throw, or do nothing.
        ///
        /// - Parameter file: The file.
        /// - Throws: `CocoaError(.fileWriteNoPermission)` when `markThrows`.
        func mark(_ file: URL) throws {
            if markThrows {
                throw CocoaError(.fileWriteNoPermission)
            }
        }

        /// The mark never takes.
        ///
        /// - Parameter file: The file.
        /// - Returns: `false`.
        func isMarked(_ file: URL) -> Bool {
            false
        }
    }

    /// A scratch folder removed after the test.
    ///
    /// - Returns: The folder.
    private func scratch() throws -> URL {
        let folder: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-att-safety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// The regular files under a folder, at any depth.
    ///
    /// - Parameter folder: The folder.
    /// - Returns: Their paths.
    private func files(under folder: URL) -> [String] {
        let walker: FileManager.DirectoryEnumerator? = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        var found: [String] = []
        while let item = walker?.nextObject() as? URL {
            if (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                found.append(item.path)
            }
        }
        return found
    }

    /// A model over a fake with the given attachments on message 1.
    ///
    /// - Parameters:
    ///   - attachments: The attachments.
    ///   - session: Where attachments are written.
    ///   - opened: Collects files handed to "open".
    /// - Returns: The model.
    private func makeModel(_ attachments: [AttachmentFile], session: AttachmentSession, opened: LockedBox<[URL]>) -> AppModel {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        service.setAttachments(attachments, for: 1)
        return AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            attachmentSession: session,
            openFile: { url in opened.update { $0.append(url) } }
        )
    }

    /// Control and invisible characters around or inside the extension do not
    /// hide a risky type; a plain document stays safe.
    func testInvisibleCharactersDoNotHideARiskyExtension() {
        for ext in ["fileloc", "terminal", "webloc", "app"] {
            let names: [String] = [
                "Invoice.\(ext)\u{1}", "Invoice.\(ext)\u{200B}", "Invoice.\(ext). . ", "Invoice.\(ext)\u{200B}. ",
                "Invoice.\(ext)\u{202E}", "Invoice\u{202E}fdp.\(ext)", "Invoice.\(ext.prefix(2))\u{202E}\(ext.dropFirst(2))",
                "Invoice.\(ext.prefix(1))\u{1}\(ext.dropFirst(1))", "Invoice.\(ext)\u{FEFF}\u{7F}",
            ]
            for name in names {
                XCTAssertTrue(RiskyFileTypes.isRisky(filename: name, mime: "application/octet-stream"), name.debugDescription)
            }
        }
        XCTAssertFalse(RiskyFileTypes.isRisky(filename: "report.pdf", mime: "application/pdf"))
        XCTAssertFalse(RiskyFileTypes.isRisky(filename: "report\u{200B}.pdf", mime: "application/pdf"))
    }

    /// A written file is judged by its name and type on disk.
    func testAWrittenFileIsJudgedByItsName() throws {
        let session: AttachmentSession = AttachmentSession(base: try scratch())
        let risky: URL = try session.write(Data("x".utf8), filename: "Invoice.fileloc\u{1}")
        XCTAssertEqual(risky.lastPathComponent, "Invoice.fileloc")
        XCTAssertTrue(RiskyFileTypes.isRisky(fileAt: risky, mime: ""))
        let safe: URL = try session.write(Data("%PDF".utf8), filename: "report.pdf")
        XCTAssertFalse(RiskyFileTypes.isRisky(fileAt: safe, mime: "application/pdf"))
    }

    /// Open and Preview refuse a name that only becomes risky once written,
    /// and leave no file behind.
    func testOpenAndPreviewRefuseANameThatBecomesRisky() async throws {
        let base: URL = try scratch()
        let session: AttachmentSession = AttachmentSession(base: base)
        let opened: LockedBox<[URL]> = LockedBox([])
        let model: AppModel = makeModel(
            [
                AttachmentFile(filename: "Invoice.fileloc\u{1}", mime: "application/octet-stream", data: Data("x".utf8)),
                AttachmentFile(filename: "Run.terminal\u{1}", mime: "text/plain", data: Data("x".utf8)),
            ],
            session: session, opened: opened)
        for index in 0..<2 {
            for action in [AttachmentAction.open, AttachmentAction.preview] {
                model.notice = nil
                let written: URL? = await model.perform(action, messageID: 1, index: index)
                XCTAssertNil(written)
                XCTAssertEqual(model.notice, RiskyFileTypes.explanation)
            }
        }
        XCTAssertNil(model.quickLookURL)
        XCTAssertEqual(opened.value, [])
        XCTAssertEqual(files(under: base), [])
    }

    /// A written attachment carries the quarantine mark.
    func testAWrittenFileIsQuarantined() throws {
        let session: AttachmentSession = AttachmentSession(base: try scratch())
        let file: URL = try session.write(Data("%PDF".utf8), filename: "report.pdf")
        XCTAssertTrue(SystemQuarantine().isMarked(file))
    }

    /// When the mark cannot be set, or is set without effect, nothing is
    /// opened or previewed, the error is reported and no file is left.
    func testOpenRefusesWhenTheQuarantineFails() async throws {
        for markThrows in [true, false] {
            let base: URL = try scratch()
            let session: AttachmentSession = AttachmentSession(base: base, quarantine: BrokenQuarantine(markThrows: markThrows))
            let opened: LockedBox<[URL]> = LockedBox([])
            let model: AppModel = makeModel(
                [AttachmentFile(filename: "report.pdf", mime: "application/pdf", data: Data("%PDF".utf8))],
                session: session, opened: opened)
            for action in [AttachmentAction.open, AttachmentAction.preview] {
                model.notice = nil
                let written: URL? = await model.perform(action, messageID: 1, index: 0)
                XCTAssertNil(written)
                XCTAssertTrue(model.notice?.hasPrefix("Could not open the attachment") == true, model.notice ?? "no notice")
            }
            XCTAssertNil(model.quickLookURL)
            XCTAssertEqual(opened.value, [])
            XCTAssertEqual(files(under: base), [], "markThrows: \(markThrows)")
            let staged: URL? = await model.stageAttachment(from: .message(1), index: 0)
            XCTAssertNil(staged)
            XCTAssertEqual(files(under: base), [])
        }
    }

    /// Save writes a quarantined file; when the mark cannot be set the save
    /// fails with the error and removes what it wrote.
    func testSaveIsQuarantinedOrRemoved() async throws {
        let base: URL = try scratch()
        let attachments: [AttachmentFile] = [AttachmentFile(filename: "report.pdf", mime: "application/pdf", data: Data("%PDF".utf8))]
        let good: AppModel = makeModel(attachments, session: AttachmentSession(base: base), opened: LockedBox([]))
        let saved: URL = base.appendingPathComponent("saved.pdf")
        let ok: Bool = await good.saveAttachment(messageID: 1, index: 0, to: saved)
        XCTAssertTrue(ok)
        XCTAssertTrue(SystemQuarantine().isMarked(saved))

        let broken: AppModel = makeModel(
            attachments, session: AttachmentSession(base: base, quarantine: BrokenQuarantine(markThrows: true)), opened: LockedBox([]))
        let failed: URL = base.appendingPathComponent("failed.pdf")
        let notOK: Bool = await broken.saveAttachment(messageID: 1, index: 0, to: failed)
        XCTAssertFalse(notOK)
        XCTAssertTrue(broken.notice?.hasPrefix("Could not save the attachment") == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: failed.path))
    }
}
