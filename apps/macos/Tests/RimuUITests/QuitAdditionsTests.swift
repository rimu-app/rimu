import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Files, images and templates still on their way into a draft when the app is asked to quit.
@MainActor
final class QuitAdditionsTests: XCTestCase {
    /// A small text file.
    private let file: IncomingFile = IncomingFile(filename: "notes.txt", mime: "text/plain", data: Data("notes".utf8))

    /// A model with a new compose window.
    ///
    /// - Parameter subject: The subject typed in it, if any.
    /// - Returns: The fake, the model and the window's editor.
    private func makeEditor(subject: String? = nil) async throws -> (FakeMailService, AppModel, ComposeModel) {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.compose)
        let editor: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        if let subject {
            editor.setSubject(subject)
        }
        return (service, model, editor)
    }

    /// Run some work a little later, while a quit waits.
    ///
    /// - Parameter work: The work.
    private func later(_ work: @escaping @MainActor () async -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            await work()
        }
    }

    /// The names of the files a draft is saved with.
    ///
    /// - Parameters:
    ///   - editor: The draft's editor.
    ///   - service: The fake.
    /// - Returns: The names; `nil` when it is not saved.
    private func savedFiles(_ editor: ComposeModel, _ service: FakeMailService) -> [String]? {
        editor.savedDraftID.flatMap { service.savedDraft($0) }.map { $0.attachments.map(\.filename) }
    }

    /// A slow file is saved with the draft, whether the draft has a subject or nothing else at all.
    func testASlowFileIsWaitedFor() async throws {
        for subject in ["With a file", nil] {
            let (service, model, editor) = try await makeEditor(subject: subject)
            editor.beginAddition()
            later {
                editor.attach([self.file])
                editor.endAddition()
            }
            let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
            XCTAssertEqual(prepared, .saved)
            XCTAssertEqual(savedFiles(editor, service), ["notes.txt"], subject ?? "blank")
        }
    }

    /// The same when the file is there before the quit; a blank window with nothing on its way is not saved.
    func testControls() async throws {
        let (service, model, editor) = try await makeEditor()
        let blank: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(blank, .saved)
        XCTAssertNil(editor.savedDraftID)
        editor.attach([file])
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(prepared, .saved)
        XCTAssertEqual(savedFiles(editor, service), ["notes.txt"])
    }

    /// A file that is not there in time ends the quit; the text is saved
    /// already, and once the file is there the next quit goes through.
    func testAFileThatTakesTooLong() async throws {
        let (service, model, editor) = try await makeEditor(subject: "Large file")
        editor.beginAddition()
        let late: QuitPreparation = await model.prepareForQuit(timeout: .milliseconds(200))
        XCTAssertEqual(late, .timedOut([editor.id]))
        XCTAssertEqual(savedFiles(editor, service), [])
        editor.attach([file])
        editor.endAddition()
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(prepared, .saved)
        XCTAssertEqual(savedFiles(editor, service), ["notes.txt"])
    }

    /// A file that cannot be read is said, the other one is kept, and the
    /// next quit, asked for by somebody who saw it, goes through.
    func testAFileThatCannotBeRead() async throws {
        let (service, model, editor) = try await makeEditor()
        editor.beginAddition()
        later {
            await editor.attach(urls: [URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)")])
            XCTAssertNotNil(editor.attachmentNotice, "the window says why")
            try? await Task.sleep(for: .milliseconds(50))
            editor.attach([self.file])
            editor.endAddition()
        }
        let failed: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(failed, .failed([editor.id]))
        XCTAssertEqual(savedFiles(editor, service), ["notes.txt"])
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(prepared, .saved)
    }

    /// An image (as a template's text) is in the draft once the editor inserted its reference.
    func testAnInsertionTheEditorHasNotMade() async throws {
        let (service, model, editor) = try await makeEditor()
        editor.insertInlineImage(IncomingFile(filename: "photo.png", mime: "image/png", data: Data([1, 2, 3])))
        let insertion: EditorInsertion = try XCTUnwrap(editor.nextInsertion)
        later {
            editor.setMarkdown(insertion.text)
            editor.insertionHandled(insertion.id)
        }
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(prepared, .saved)
        let saved: DraftInfo = try XCTUnwrap(editor.savedDraftID.flatMap { service.savedDraft($0) })
        XCTAssertEqual(saved.markdown, insertion.text)
        XCTAssertEqual(saved.attachments.map(\.filename), ["photo.png"])
    }

    /// A message whose Send still waits for a file is queued before the quit goes on.
    func testASendThatWaitsForAFile() async throws {
        let (service, model, editor) = try await makeEditor(subject: "Sent with a file")
        editor.setAddresses(.to, "anna@example.com")
        editor.beginAddition()
        let sending: Task<Int64?, Never> = Task { await editor.send() }
        try await QuickReplyFixtures.waitUntil { editor.phase == .sending }
        later {
            editor.attach([self.file])
            editor.endAddition()
        }
        let prepared: QuitPreparation = await model.prepareForQuit(timeout: .seconds(3))
        XCTAssertEqual(prepared, .saved)
        XCTAssertEqual(try service.waitingOutbox().count, 1, "it is in the Outbox")
        let queued: Int64? = await sending.value
        XCTAssertNotNil(queued)
    }
}
