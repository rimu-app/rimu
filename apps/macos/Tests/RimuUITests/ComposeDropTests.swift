import Foundation
import RimuCore
import UniformTypeIdentifiers
import XCTest

@testable import RimuUI

/// Drops on the compose window: what dragged content becomes (inline images,
/// attachments or ordinary text handling), and the model side of a file drop.
@MainActor
final class ComposeDropTests: XCTestCase {
    /// A dropped file of a type.
    ///
    /// - Parameters:
    ///   - name: The file name.
    ///   - type: Its type, if known.
    /// - Returns: The file.
    private func file(_ name: String, _ type: UTType?) -> DroppedFile {
        DroppedFile(url: URL(fileURLWithPath: "/tmp/\(name)"), type: type)
    }

    /// On the editor: image files become inline images, other files
    /// attachments, all of them; image data without files becomes an inline
    /// image; anything else (text) is left to the text view.
    func testEditorPlan() {
        let photo: DroppedFile = file("photo.jpeg", .jpeg)
        let shot: DroppedFile = file("shot.png", .png)
        let pdf: DroppedFile = file("report.pdf", .pdf)
        let unknown: DroppedFile = file("blob", nil)
        XCTAssertEqual(
            ComposeDropPlan.forEditor(DragContents(files: [photo, pdf, shot, unknown], hasImageData: true)),
            .files(inline: [photo.url, shot.url], attach: [pdf.url, unknown.url]))
        XCTAssertEqual(ComposeDropPlan.forEditor(DragContents(files: [pdf], hasImageData: false)), .files(inline: [], attach: [pdf.url]))
        XCTAssertEqual(ComposeDropPlan.forEditor(DragContents(files: [], hasImageData: true)), .inlineImageData)
        XCTAssertEqual(ComposeDropPlan.forEditor(DragContents(files: [], hasImageData: false)), .defaultHandling)
        XCTAssertEqual(
            ComposeDropPlan.forEditor(DragContents(files: [file("vector.svg", .svg)], hasImageData: false)),
            .files(inline: [URL(fileURLWithPath: "/tmp/vector.svg")], attach: []), "any type conforming to image")
    }

    /// A file's type comes from the file system, else its extension.
    func testDroppedFileType() throws {
        let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image: URL = directory.appendingPathComponent("a.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: image)
        XCTAssertTrue(DroppedFile(url: image).isImage)
        XCTAssertFalse(DroppedFile(url: directory.appendingPathComponent("b.txt")).isImage)
    }

    /// The model side: dropped images are added inline and their references
    /// inserted at the cursor; other files become attachments.
    func testModelHandlesADrop() async throws {
        let directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image: URL = directory.appendingPathComponent("Fjord.png")
        let pdf: URL = directory.appendingPathComponent("Report.pdf")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: image)
        try Data("%PDF".utf8).write(to: pdf)
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        let compose: ComposeModel = ComposeModel(
            draft: ComposeDraft(accountID: 1), accounts: try service.accounts(), initialFocus: .body, service: service,
            previewDebounce: .zero, autosaveDelay: .seconds(3600))

        await compose.drop(inline: [image], attach: [pdf])

        XCTAssertEqual(compose.draft.attachments.map(\.filename), ["Fjord.png", "Report.pdf"])
        XCTAssertNotNil(compose.draft.attachments[0].inlineCid)
        XCTAssertNil(compose.draft.attachments[1].inlineCid)
        let reference: String = try XCTUnwrap(compose.pendingInsertion)
        XCTAssertTrue(reference.hasPrefix("![Fjord](cid:"), reference)
        XCTAssertFalse(reference.contains(directory.path), "never the path")
    }

    /// While the core has the message, for Send or for Undo of Cancel, the
    /// window and the editor refuse a drop, so its file is not lost without
    /// a word; after a failure they take drops again.
    func testADropIsRefusedWhileTheCoreHasTheMessage() async throws {
        let file: URL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("terms".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        for undoes in [false, true] {
            let name: String = "undo: \(undoes)"
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            model.openCompose(ComposeDraft(accountID: 1, to: "anna@example.com", subject: "Hi", markdown: "Hello"), focus: .body)
            let compose: ComposeModel = try XCTUnwrap(model.compose.models.values.first, name)
            await compose.saveNow(force: true)
            service.sendDelay = 0.3
            service.failSend(with: RimuError.Storage(message: "disk full"))
            let sending: Task<Void, Never> = Task { @MainActor in
                if undoes {
                    _ = await compose.holdForQueueing()
                } else {
                    _ = await compose.send()
                }
            }
            try await QuickReplyFixtures.waitUntil { compose.isHandedOff }
            XCTAssertFalse(ComposeDrop.attach([NSItemProvider(object: file as NSURL)], to: compose), name)
            XCTAssertFalse(compose.takeDrop(inline: [], attach: [file]), name)
            XCTAssertFalse(compose.isAdding, name)
            await sending.value
            if undoes {
                compose.endHold(queued: nil)
            }
            XCTAssertTrue(compose.draft.attachments.isEmpty, name)

            XCTAssertTrue(ComposeDrop.attach([NSItemProvider(object: file as NSURL)], to: compose), name)
            XCTAssertTrue(compose.takeDrop(inline: [], attach: [file]), name)
            try await QuickReplyFixtures.waitUntil { !compose.isAdding }
            XCTAssertEqual(
                compose.draft.attachments.map(\.filename), [file.lastPathComponent, file.lastPathComponent], name)
            service.sendDelay = 0
            service.failSend(with: nil)
            let sent: Int64? = await compose.send()
            XCTAssertNotNil(sent, name)
            XCTAssertFalse(ComposeDrop.attach([NSItemProvider(object: file as NSURL)], to: compose), name)
        }
    }
}
