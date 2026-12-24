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
        /// Whether the volume keeps extended attributes (else it provably cannot hold the mark).
        var volumeHoldsAttributes: Bool = true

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

        /// The volume as configured.
        ///
        /// - Parameter file: The file.
        /// - Returns: `volumeHoldsAttributes`.
        func canHoldAttributes(_ file: URL) -> Bool {
            volumeHoldsAttributes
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
        for (markThrows, holds) in [(true, true), (false, true), (true, false), (false, false)] {
            let base: URL = try scratch()
            let session: AttachmentSession = AttachmentSession(
                base: base, quarantine: BrokenQuarantine(markThrows: markThrows, volumeHoldsAttributes: holds))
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

    /// The entries left in a folder, hidden ones included.
    ///
    /// - Parameter folder: The folder.
    /// - Returns: Their names, sorted.
    private func entries(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    /// An existing file with the given bytes and the execute bit.
    ///
    /// - Parameters:
    ///   - folder: Where it goes.
    ///   - name: Its name.
    /// - Returns: The file.
    private func existing(in folder: URL, named name: String) throws -> URL {
        let file: URL = folder.appendingPathComponent(name)
        try Data("original".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    /// Save As over an existing file whose new copy cannot be marked keeps the
    /// original, reports the error and leaves nothing else behind.
    func testFailedSaveAsKeepsTheOriginal() async throws {
        let attachments: [AttachmentFile] = [AttachmentFile(filename: "report.pdf", mime: "application/pdf", data: Data("%PDF".utf8))]
        for markThrows in [true, false] {
            let folder: URL = try scratch()
            let original: URL = try existing(in: folder, named: "report.pdf")
            let model: AppModel = makeModel(
                attachments, session: AttachmentSession(base: try scratch(), quarantine: BrokenQuarantine(markThrows: markThrows)),
                opened: LockedBox([]))
            let saved: Bool = await model.saveAttachment(messageID: 1, index: 0, to: original)
            XCTAssertFalse(saved)
            XCTAssertTrue(model.notice?.hasPrefix("Could not save the attachment") == true, model.notice ?? "no notice")
            XCTAssertEqual(try Data(contentsOf: original), Data("original".utf8), "markThrows: \(markThrows)")
            XCTAssertEqual(try entries(in: folder), ["report.pdf"])
        }
    }

    /// Save As over an existing file ends with the new bytes, the quarantine
    /// mark and no execute bit, and leaves nothing else behind; so does a new name.
    func testSaveAsReplacesAndMarks() async throws {
        let folder: URL = try scratch()
        let original: URL = try existing(in: folder, named: "report.pdf")
        let model: AppModel = makeModel(
            [AttachmentFile(filename: "report.pdf", mime: "application/pdf", data: Data("%PDF".utf8))],
            session: AttachmentSession(base: try scratch()), opened: LockedBox([]))
        let replaced: Bool = await model.saveAttachment(messageID: 1, index: 0, to: original)
        XCTAssertTrue(replaced)
        XCTAssertEqual(try Data(contentsOf: original), Data("%PDF".utf8))
        XCTAssertTrue(SystemQuarantine().isMarked(original))
        let mode: Int = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: original.path)[.posixPermissions] as? Int)
        XCTAssertEqual(mode & 0o111, 0)

        let fresh: URL = folder.appendingPathComponent("new name.pdf")
        let created: Bool = await model.saveAttachment(messageID: 1, index: 0, to: fresh)
        XCTAssertTrue(created)
        XCTAssertEqual(try Data(contentsOf: fresh), Data("%PDF".utf8))
        XCTAssertTrue(SystemQuarantine().isMarked(fresh))
        XCTAssertEqual(try entries(in: folder), ["new name.pdf", "report.pdf"])
    }

    /// On a volume that provably cannot hold extended attributes the file is
    /// saved without the mark, as browsers do; where it can, a mark that does
    /// not take fails the save (see `testFailedSaveAsKeepsTheOriginal`).
    func testSaveToAVolumeWithoutAttributes() async throws {
        for markThrows in [true, false] {
            let folder: URL = try scratch()
            let model: AppModel = makeModel(
                [AttachmentFile(filename: "report.pdf", mime: "application/pdf", data: Data("%PDF".utf8))],
                session: AttachmentSession(
                    base: try scratch(), quarantine: BrokenQuarantine(markThrows: markThrows, volumeHoldsAttributes: false)),
                opened: LockedBox([]))
            let destination: URL = folder.appendingPathComponent("report.pdf")
            let saved: Bool = await model.saveAttachment(messageID: 1, index: 0, to: destination)
            XCTAssertTrue(saved, model.notice ?? "")
            XCTAssertEqual(try Data(contentsOf: destination), Data("%PDF".utf8))
            XCTAssertEqual(try entries(in: folder), ["report.pdf"])
        }
    }

    /// A dropped promise over an existing file whose copy cannot be marked
    /// fails and keeps the original; with a working mark it is replaced and marked.
    func testPromiseKeepsTheOriginalWhenTheMarkFails() async throws {
        let attachments: [AttachmentFile] = [AttachmentFile(filename: "report.pdf", mime: "application/pdf", data: Data("%PDF".utf8))]
        for working in [false, true] {
            let folder: URL = try scratch()
            let original: URL = try existing(in: folder, named: "report.pdf")
            let session: AttachmentSession = working
                ? AttachmentSession(base: try scratch())
                : AttachmentSession(base: try scratch(), quarantine: BrokenQuarantine(markThrows: false))
            let model: AppModel = makeModel(attachments, session: session, opened: LockedBox([]))
            let provider: AttachmentPromiseProvider = AttachmentPromiseProvider.make(
                model: model, item: AttachmentDragItem(source: .message(1), index: 0, filename: "report.pdf", mime: "application/pdf"))
            let failure: Error? = await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
                provider.filePromiseProvider(provider, writePromiseTo: original) { error in
                    continuation.resume(returning: error)
                }
            }
            XCTAssertEqual(failure == nil, working)
            XCTAssertEqual(try Data(contentsOf: original), Data(working ? "%PDF".utf8 : "original".utf8))
            XCTAssertEqual(SystemQuarantine().isMarked(original), working)
            XCTAssertEqual(try entries(in: folder), ["report.pdf"])
        }
    }

    /// Download Image takes a free name, marks the file and leaves nothing
    /// else; a mark that fails or does not take saves nothing; a volume
    /// without attributes saves the file unmarked.
    func testDownloadImageIsMarkedOrNotSaved() throws {
        let image: MessageImageFile = MessageImageFile(data: Data("png".utf8), mime: "image/png", filename: "photo.png")
        let folder: URL = try scratch()
        _ = try existing(in: folder, named: "photo.png")
        let saved: URL = try MessageImageActions.save(image, in: folder, marking: AttachmentSession(base: try scratch()))
        XCTAssertEqual(saved.lastPathComponent, "photo 2.png")
        XCTAssertEqual(try Data(contentsOf: saved), Data("png".utf8))
        XCTAssertTrue(SystemQuarantine().isMarked(saved))
        XCTAssertEqual(try entries(in: folder), ["photo 2.png", "photo.png"])

        for markThrows in [true, false] {
            let empty: URL = try scratch()
            let broken: AttachmentSession = AttachmentSession(base: try scratch(), quarantine: BrokenQuarantine(markThrows: markThrows))
            XCTAssertThrowsError(try MessageImageActions.save(image, in: empty, marking: broken))
            XCTAssertEqual(try entries(in: empty), [])

            let other: URL = try scratch()
            let unmarkable: AttachmentSession = AttachmentSession(
                base: try scratch(), quarantine: BrokenQuarantine(markThrows: markThrows, volumeHoldsAttributes: false))
            let plain: URL = try MessageImageActions.save(image, in: other, marking: unmarkable)
            XCTAssertEqual(try entries(in: other), [plain.lastPathComponent])
        }
    }

    /// Save As over an existing file keeps its read and write bits and drops
    /// its execute bits, so it never becomes more accessible; a new file is 0644.
    func testSaveAsKeepsTheReplacedFilesAccess() async throws {
        let model: AppModel = makeModel(
            [AttachmentFile(filename: "report.pdf", mime: "application/pdf", data: Data("%PDF".utf8))],
            session: AttachmentSession(base: try scratch()), opened: LockedBox([]))
        for (before, after) in [(0o600, 0o600), (0o755, 0o644), (0o700, 0o600), (0o640, 0o640), (0o4777, 0o666)] {
            let folder: URL = try scratch()
            let original: URL = folder.appendingPathComponent("report.pdf")
            try Data("original".utf8).write(to: original)
            try FileManager.default.setAttributes([.posixPermissions: before], ofItemAtPath: original.path)
            let saved: Bool = await model.saveAttachment(messageID: 1, index: 0, to: original)
            XCTAssertTrue(saved, model.notice ?? "")
            let mode: Int = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: original.path)[.posixPermissions] as? Int)
            XCTAssertEqual(mode, after, "replacing \(String(before, radix: 8))")
            XCTAssertTrue(SystemQuarantine().isMarked(original))
        }
        let fresh: URL = try scratch().appendingPathComponent("new.pdf")
        let created: Bool = await model.saveAttachment(messageID: 1, index: 0, to: fresh)
        XCTAssertTrue(created)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: fresh.path)[.posixPermissions] as? Int, 0o644)
    }

    /// Only "not supported" on set, or "not found" right after a successful
    /// set, proves a volume cannot hold attributes; every other error from
    /// either call counts as a volume that can, so the strict rule applies.
    func testTheProbeJudgesOnlyUnsupportedAsProof() {
        let rows: [(setError: Int32?, readError: Int32?, holds: Bool)] = [
            (ENOTSUP, nil, false), (EOPNOTSUPP, nil, false),
            (EACCES, nil, true), (EPERM, nil, true), (EIO, nil, true), (EROFS, nil, true),
            (ENOSPC, nil, true), (ERANGE, nil, true), (EINTR, nil, true), (ENOENT, nil, true),
            (nil, ENOATTR, false),
            (nil, EACCES, true), (nil, EPERM, true), (nil, EIO, true), (nil, ERANGE, true),
            (nil, EINTR, true), (nil, ENOTSUP, true), (nil, nil, true),
        ]
        for row in rows {
            XCTAssertEqual(
                SystemQuarantine.canHoldAttributes(setError: row.setError, readError: row.readError), row.holds,
                "set \(String(describing: row.setError)), read \(String(describing: row.readError))")
        }
    }

    /// The system's probe finds that a normal volume keeps extended attributes,
    /// and leaves no test attribute behind.
    func testTheSystemProbeSeesAttributes() throws {
        let file: URL = try scratch().appendingPathComponent("probe")
        try Data("x".utf8).write(to: file)
        let before: Int = listxattr(file.path, nil, 0, XATTR_NOFOLLOW)
        XCTAssertTrue(SystemQuarantine().canHoldAttributes(file))
        XCTAssertEqual(listxattr(file.path, nil, 0, XATTR_NOFOLLOW), before)
    }

    /// Characters that reverse the text after them do not reach the saved name.
    func testANameCannotBeReversed() {
        XCTAssertEqual(AttachmentSession.sanitizedName("invoice\u{202E}fdp.exe"), "invoicefdp.exe")
        XCTAssertEqual(AttachmentSession.sanitizedName("\u{2066}a\u{2069}.txt"), "a.txt")
    }
}
