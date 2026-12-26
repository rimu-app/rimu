import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Settings › Templates over the fake core: the list, the editor's save and
/// its name rule, Remove with undo, files and their copies.
@MainActor
final class TemplatesFlowTests: XCTestCase {
    /// A model over a fake with one account "Gleb Vodovozov".
    ///
    /// - Returns: The fake and the model, loaded.
    private func makeApp() async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Gleb Vodovozov")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        return (service, model)
    }

    /// Save a template through the editor.
    ///
    /// - Parameters:
    ///   - model: The app model.
    ///   - name: Its name.
    ///   - subject: Its subject.
    ///   - text: Its text.
    private func add(_ model: AppModel, name: String, subject: String = "", text: String) async {
        model.beginAddTemplate()
        model.templates.editor?.name = name
        model.templates.editor?.subject = subject
        model.templates.editor?.markdown = text
        await model.saveTemplateEditor()
    }

    /// The page comes after Rules, with the book.
    func testPaneFollowsRules() throws {
        let panes: [SettingsPane] = SettingsPane.allCases
        let rules: Int = try XCTUnwrap(panes.firstIndex(of: .rules))
        XCTAssertEqual(panes[rules + 1], .templates)
        XCTAssertEqual(SettingsPane.templates.title, "Templates")
        XCTAssertEqual(SettingsPane.templates.icon, .book)
    }

    /// Save needs a name and a text; saved templates are listed by name.
    func testSaveAndSorting() async throws {
        let (_, model) = await makeApp()
        XCTAssertTrue(model.templates.templates.isEmpty)
        model.beginAddTemplate()
        let editor: TemplateEditorModel = try XCTUnwrap(model.templates.editor)
        XCTAssertEqual(editor.title, "New template")
        XCTAssertFalse(editor.canSave)
        editor.name = "  "
        editor.markdown = "Hello"
        XCTAssertFalse(editor.canSave, "a name of spaces is no name")
        editor.name = "meeting follow-up"
        editor.markdown = " \n"
        XCTAssertFalse(editor.canSave, "a text of spaces is no text")
        editor.markdown = "Thanks for your time."
        XCTAssertTrue(editor.canSave)
        await model.saveTemplateEditor()
        XCTAssertNil(model.templates.editor)

        await add(model, name: "Intro call", text: "Hi")
        await add(model, name: "invoice received", text: "Thanks")

        XCTAssertEqual(model.templates.templates.map(\.name), ["Intro call", "invoice received", "meeting follow-up"])
    }

    /// Two templates cannot share a name, whatever its case and the spaces around it; the dialog says so and stays.
    func testNameIsUnique() async throws {
        let (service, model) = await makeApp()
        await add(model, name: "Intro call", text: "Hi")

        await add(model, name: "  INTRO CALL ", text: "Other")

        let editor: TemplateEditorModel = try XCTUnwrap(model.templates.editor, "the dialog stays")
        XCTAssertEqual(editor.problem, "Another template already has this name.")
        XCTAssertEqual(try service.templates().count, 1)
        editor.name = "Intro call 2"
        XCTAssertNil(editor.problem, "a new name clears the line")
        await model.saveTemplateEditor()
        XCTAssertNil(model.templates.editor)
        XCTAssertEqual(model.templates.templates.map(\.name), ["Intro call", "Intro call 2"])
    }

    /// Editing keeps the template's own name available to it and replaces its text.
    func testEdit() async throws {
        let (_, model) = await makeApp()
        await add(model, name: "Intro call", subject: "Hello", text: "Hi")
        let id: Int64 = try XCTUnwrap(model.templates.templates.first?.id)

        model.beginEditTemplate(id)
        let editor: TemplateEditorModel = try XCTUnwrap(model.templates.editor)
        XCTAssertEqual(editor.title, "Edit template")
        XCTAssertEqual(editor.subject, "Hello")
        editor.markdown = "Hi {first name}"
        await model.saveTemplateEditor()

        XCTAssertNil(model.templates.editor)
        XCTAssertEqual(model.templates.templates.map(\.markdown), ["Hi {first name}"])
        XCTAssertEqual(model.templates.templates.map(\.id), [id])
    }

    /// Cancel changes nothing.
    func testCancel() async {
        let (service, model) = await makeApp()
        model.beginAddTemplate()
        model.templates.editor?.name = "A"
        model.templates.editor?.markdown = "B"
        model.cancelTemplateEditor()
        XCTAssertNil(model.templates.editor)
        XCTAssertEqual(try service.templates().count, 0)
    }

    /// A store that fails keeps the dialog open with the reason.
    func testSaveFailureStaysInTheDialog() async throws {
        let (service, model) = await makeApp()
        service.templateStore.fail(with: .Storage(message: "disk full"))
        await add(model, name: "A", text: "B")
        let editor: TemplateEditorModel = try XCTUnwrap(model.templates.editor)
        XCTAssertEqual(editor.problem?.hasPrefix("Could not save the template"), true)
    }

    /// While a template is saved nothing in the dialog changes it, on screen
    /// either; after a refusal it takes changes again.
    func testTheEditorIsLockedWhileItSaves() async throws {
        let (service, model) = await makeApp()
        await add(model, name: "Intro call", text: "Hi")
        let hold: HeldCall = HeldCall()
        service.templateStore.beforeSave { hold.wait() }
        let file: TemplateFileInfo = TemplateFileInfo(filename: "a.pdf", mime: "application/pdf", size: 3, key: "k")
        model.beginAddTemplate(prefill: TemplatePrefill(subject: "S", markdown: "Hello"))
        let editor: TemplateEditorModel = try XCTUnwrap(model.templates.editor)
        editor.name = "Intro call"
        editor.add(file)
        editor.toggleFieldMenu()
        let fields: TextFieldsWindow = try await TextFieldsWindow(TemplateEditorDialog(model: model, editor: editor))
        defer { fields.close() }
        XCTAssertEqual(fields.texts, ["Intro call", "S"])

        let save: Task<Void, Never> = Task { await model.saveTemplateEditor() }
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        XCTAssertFalse(editor.showsFieldMenu)
        for place in [0, 1] {
            try await fields.type("W", into: place)
        }
        XCTAssertEqual(fields.texts, ["Intro call", "S"])
        editor.markdown = "Other"
        editor.removeFile("k")
        editor.toggleFieldMenu()
        editor.insertField(.firstName)
        XCTAssertEqual([editor.name, editor.subject, editor.markdown], ["Intro call", "S", "Hello"])
        XCTAssertEqual(editor.files, [file])
        XCTAssertFalse(editor.showsFieldMenu)
        XCTAssertNil(editor.nextInsertion)
        hold.release()
        await save.value

        XCTAssertEqual(editor.problem, TemplateText.nameTaken)
        try await fields.type("Z", into: 0)
        XCTAssertEqual(editor.name, "Z")
        XCTAssertEqual(fields.texts, ["Z", "S"])
    }

    /// Remove deletes at once and offers undo in the Settings window; Undo brings the template back.
    func testRemoveAndUndo() async throws {
        let (service, model) = await makeApp()
        await add(model, name: "Intro call", text: "Hi")
        let id: Int64 = try XCTUnwrap(model.templates.templates.first?.id)

        await model.removeTemplate(id)

        XCTAssertTrue(model.templates.templates.isEmpty)
        let offer: UndoOffer = try XCTUnwrap(model.undo.offer)
        XCTAssertEqual(offer.label, "Removed Intro call")
        XCTAssertTrue(UndoToastStyle.showsInSettings(offer))

        await model.undoFromBar()

        XCTAssertEqual(model.templates.templates.map(\.name), ["Intro call"])
        XCTAssertEqual(try service.templates().map(\.id), [id])
    }

    /// The "Insert Field" menu: the examples, the default account's own name, and a field put at the cursor.
    func testFieldMenu() async throws {
        let (_, model) = await makeApp()
        model.beginAddTemplate()
        let editor: TemplateEditorModel = try XCTUnwrap(model.templates.editor)
        XCTAssertEqual(
            editor.fieldRows.prefix(5).map(\.example), ["Anna", "Anna Petrova", "anna@petrova.studio", "Gleb", "Gleb Vodovozov"])
        XCTAssertEqual(editor.fieldRows.last?.example, TemplateFields.dateText(Date()))
        XCTAssertEqual(editor.fieldRows.filter(\.startsGroup).map(\.field), [.myFirstName])

        editor.toggleFieldMenu()
        XCTAssertTrue(editor.showsFieldMenu)
        XCTAssertEqual(editor.highlightedField, .firstName)
        editor.moveFieldHighlight(by: -1)
        XCTAssertEqual(editor.highlightedField, .firstName, "the highlight stops at the top")
        editor.moveFieldHighlight(by: 2)
        editor.insertField()

        XCTAssertFalse(editor.showsFieldMenu)
        XCTAssertEqual(editor.pendingInsertion, "{email address}")
        editor.insertionHandled()
        XCTAssertNil(editor.pendingInsertion)
    }

    /// Write files into a folder of their own.
    ///
    /// - Parameter files: Names and sizes.
    /// - Returns: The files.
    private func write(_ files: [(String, Int)]) throws -> [URL] {
        let folder: URL = FileManager.default.temporaryDirectory.appendingPathComponent("templates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return try files.map { name, size in
            let url: URL = folder.appendingPathComponent(name)
            try Data(repeating: 7, count: size).write(to: url)
            return url
        }
    }

    /// "Attach File" keeps copies with the template; the list counts them; a removed file is no longer saved.
    func testFilesAreKeptWithTheTemplate() async throws {
        let (service, model) = await makeApp()
        model.beginAddTemplate()
        let editor: TemplateEditorModel = try XCTUnwrap(model.templates.editor)
        editor.name = "Prices"
        editor.markdown = "The price list is attached."

        await model.attachTemplateFiles(urls: try write([("Price list.pdf", 300), ("Terms.pdf", 200), ("Old.pdf", 100)]))

        XCTAssertEqual(editor.files.map(\.filename), ["Price list.pdf", "Terms.pdf", "Old.pdf"])
        XCTAssertEqual(editor.fileBytes, 600)
        editor.removeFile(try XCTUnwrap(editor.files.last?.key))
        await model.saveTemplateEditor()

        let saved: TemplateInfo = try XCTUnwrap(model.templates.templates.first)
        XCTAssertEqual(saved.files.map(\.filename), ["Price list.pdf", "Terms.pdf"])
        XCTAssertEqual(TemplateText.summary(of: saved), "The price list is attached. · 2 files")
        try await QuickReplyFixtures.waitUntil { service.templateStore.keptKeys.count == 2 }
        XCTAssertEqual(service.templateStore.keptKeys, saved.files.map(\.key).sorted(), "the removed file's copy is gone")
    }

    /// A template holds up to 25 MB of files: a file that would pass that is not added, and the dialog says so.
    func testFileLimit() async throws {
        let (service, model) = await makeApp()
        model.beginAddTemplate()
        let editor: TemplateEditorModel = try XCTUnwrap(model.templates.editor)
        editor.add(service.templateStore.storeHollowFile(filename: "Big.zip", size: 25 * 1024 * 1024 - 10))

        await model.attachTemplateFiles(urls: try write([("Small.txt", 10), ("One more.txt", 1)]))

        XCTAssertEqual(editor.files.map(\.filename), ["Big.zip", "Small.txt"], "exactly 25 MB fits")
        XCTAssertEqual(editor.problem, "A template can hold up to 25 MB of files.")
    }

    /// The store's own answer for too many bytes is said the same way.
    func testTooLargeAnswerFromTheStore() async throws {
        let (service, model) = await makeApp()
        model.beginAddTemplate()
        let editor: TemplateEditorModel = try XCTUnwrap(model.templates.editor)
        editor.name = "A"
        editor.markdown = "B"
        editor.add(service.templateStore.storeHollowFile(filename: "Big.zip", size: 26 * 1024 * 1024))
        await model.saveTemplateEditor()
        XCTAssertEqual(model.templates.editor?.problem, "A template can hold up to 25 MB of files.")
    }

    /// A removed template's copies stay while Undo can bring it back, and Undo does bring it back with them.
    func testRemovedTemplateKeepsItsFilesForUndo() async throws {
        let (service, model) = await makeApp()
        model.beginAddTemplate()
        model.templates.editor?.name = "Prices"
        model.templates.editor?.markdown = "Attached."
        await model.attachTemplateFiles(urls: try write([("Price list.pdf", 300)]))
        await model.saveTemplateEditor()
        let saved: TemplateInfo = try XCTUnwrap(model.templates.templates.first)
        let key: String = try XCTUnwrap(saved.files.first?.key)

        await model.removeTemplate(saved.id)
        let before: Int = service.templateStore.collectCalls.count
        model.cancelTemplateEditor()  // any later clean-up
        try await QuickReplyFixtures.waitUntil { service.templateStore.collectCalls.count > before }

        XCTAssertEqual(service.templateStore.collectCalls.last, [key], "the copy is kept for Undo")
        XCTAssertEqual(service.templateStore.keptKeys, [key])

        await model.undoFromBar()

        XCTAssertEqual(model.templates.templates.first?.files.map(\.key), [key])
        XCTAssertNotNil(service.templateStore.data(key: key))
    }

    /// Once the Undo is gone, the next clean-up deletes the copies.
    func testCopiesGoWhenTheUndoIsGone() async throws {
        let (service, model) = await makeApp()
        model.beginAddTemplate()
        model.templates.editor?.name = "Prices"
        model.templates.editor?.markdown = "Attached."
        await model.attachTemplateFiles(urls: try write([("Price list.pdf", 300)]))
        await model.saveTemplateEditor()
        let saved: TemplateInfo = try XCTUnwrap(model.templates.templates.first)
        await model.removeTemplate(saved.id)

        model.undo.forget { _ in true }
        model.cancelTemplateEditor()

        try await QuickReplyFixtures.waitUntil { service.templateStore.keptKeys.isEmpty }
        XCTAssertEqual(service.templateStore.keptKeys, [])
    }

    /// Open the editor on a new template "Prices", begin to attach files whose copies wait, and press Save.
    ///
    /// - Parameters:
    ///   - choices: The files of every "Attach File", with their sizes; the copy of "Bad.pdf" fails.
    ///   - service: The fake.
    ///   - model: The app model.
    /// - Returns: The editor, the held copies and the attaching and the save.
    private func saveWhileAttaching(
        _ choices: [[(String, Int)]], _ service: FakeMailService, _ model: AppModel
    ) async throws -> (TemplateEditorModel, HeldCall, [Task<Void, Never>]) {
        let hold: HeldCall = HeldCall()
        service.templateStore.beforeStoringFile { name in
            hold.wait()
            if name == "Bad.pdf" {
                throw RimuError.Storage(message: "disk full")
            }
        }
        model.beginAddTemplate(prefill: TemplatePrefill(markdown: "Attached."))
        let editor: TemplateEditorModel = try XCTUnwrap(model.templates.editor)
        editor.name = "Prices"
        var tasks: [Task<Void, Never>] = []
        for files in choices {
            let urls: [URL] = try write(files)
            tasks.append(Task { await model.attachTemplateFiles(urls: urls) })
        }
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        tasks.append(Task { await model.saveTemplateEditor() })
        try await QuickReplyFixtures.waitUntil { editor.isSaving }
        try await Task.sleep(for: .milliseconds(50))
        return (editor, hold, tasks)
    }

    /// Save waits for the files that are still being copied, and they are in the template.
    func testSaveWaitsForFilesBeingAttached() async throws {
        let (service, model) = await makeApp()
        let (editor, hold, tasks) = try await saveWhileAttaching([[("A.pdf", 1), ("B.pdf", 2)], [("C.pdf", 3)]], service, model)
        XCTAssertEqual(try service.templates().count, 0)
        XCTAssertTrue(model.templates.editor === editor)
        XCTAssertFalse(editor.canSave)
        hold.release()
        for task in tasks {
            await task.value
        }
        let saved: TemplateInfo = try XCTUnwrap(model.templates.templates.first)
        XCTAssertEqual(saved.files.map(\.filename).sorted(), ["A.pdf", "B.pdf", "C.pdf"])
        XCTAssertEqual(service.templateStore.keptKeys, saved.files.map(\.key).sorted())
        XCTAssertNil(model.templates.editor)
    }

    /// A file cannot be copied, or does not fit, while Save waits for it:
    /// nothing is saved and the dialog says why, also when a later file
    /// works. Save then takes what is there; after Cancel no copy stays.
    func testAFailedCopyStopsTheSave() async throws {
        let cases: [(file: String, size: Int, problem: String)] = [
            ("Bad.pdf", 1, "Could not read the file"), ("Big.pdf", 25 * 1024 * 1024, TemplateText.tooLarge),
        ]
        for (file, size, problem) in cases {
            for savesAgain in [true, false] {
                let (service, model) = await makeApp()
                let (editor, hold, tasks) = try await saveWhileAttaching(
                    [[("A.pdf", 1), (file, size), ("C.pdf", 3)]], service, model)
                hold.release()
                for task in tasks {
                    await task.value
                }
                XCTAssertTrue(model.templates.editor === editor)
                XCTAssertEqual(editor.problem?.hasPrefix(problem), true)
                XCTAssertEqual(try service.templates().count, 0)
                XCTAssertEqual(editor.files.map(\.filename), ["A.pdf", "C.pdf"])
                XCTAssertTrue(editor.canSave)
                if savesAgain {
                    await model.saveTemplateEditor()
                    XCTAssertEqual(try service.templates().first?.files.count, 2)
                } else {
                    model.cancelTemplateEditor()
                    try await QuickReplyFixtures.waitUntil { service.templateStore.keptKeys.isEmpty }
                }
            }
        }
    }

    /// Cancel while Save waits for a file stores nothing and leaves no copy,
    /// nor does Cancel of a save the store then refuses.
    func testCancelWhileSaveWaits() async throws {
        for isRefused in [false, true] {
            let (service, model) = await makeApp()
            if isRefused {
                await add(model, name: "Prices", text: "Hi")
            }
            let (_, hold, tasks) = try await saveWhileAttaching([[("A.pdf", 1), ("B.pdf", 2)]], service, model)
            let writing: HeldCall = HeldCall()
            service.templateStore.beforeSave { writing.wait() }
            if isRefused {
                hold.release()
                try await QuickReplyFixtures.waitUntil { writing.isWaiting }
            }
            model.cancelTemplateEditor()
            hold.release()
            writing.release()
            for task in tasks {
                await task.value
            }
            XCTAssertEqual(writing.isWaiting, isRefused)
            XCTAssertEqual(try service.templates().count, isRefused ? 1 : 0)
            XCTAssertNil(model.templates.editor)
            try await QuickReplyFixtures.waitUntil { service.templateStore.keptKeys.isEmpty }
        }
    }

    /// Open the file panel for a template with a name and a text, and press Save while it is open.
    ///
    /// - Parameter model: The app.
    /// - Returns: The editor, what answers the panel (no files: Cancel), and the attaching and the save.
    private func saveWithOpenPanel(
        _ model: AppModel
    ) async throws -> (TemplateEditorModel, AsyncStream<[URL]>.Continuation, [Task<Void, Never>]) {
        model.beginAddTemplate(prefill: TemplatePrefill(markdown: "Attached."))
        let editor: TemplateEditorModel = try XCTUnwrap(model.templates.editor)
        editor.name = "Prices"
        let (answers, answer) = AsyncStream<[URL]>.makeStream()
        var isOpen: Bool = false
        let attaching: Task<Void, Never> = Task {
            await model.attachTemplateFiles(choosing: {
                isOpen = true
                for await urls in answers {
                    return urls
                }
                return []
            })
        }
        try await QuickReplyFixtures.waitUntil { isOpen }
        let saving: Task<Void, Never> = Task { await model.saveTemplateEditor() }
        try await Task.sleep(for: .milliseconds(100))
        return (editor, answer, [attaching, saving])
    }

    /// Save waits for a file panel that is open: the template has what is
    /// chosen in it, and after its Cancel is saved as it is.
    func testSaveWaitsForAnOpenFilePanel() async throws {
        for files in [[("A.pdf", 1), ("B.pdf", 2)], []] {
            let (service, model) = await makeApp()
            let (_, answer, tasks) = try await saveWithOpenPanel(model)
            XCTAssertEqual(try service.templates().count, 0)
            answer.yield(try write(files))
            for task in tasks {
                await task.value
            }
            XCTAssertEqual(model.templates.templates.first?.files.map(\.filename), files.map(\.0))
            XCTAssertNil(model.templates.editor)
        }
    }

    /// A file chosen in a panel that was open at Save does not fit: nothing is saved and the dialog says why.
    func testAFailedChoiceInAnOpenPanelStopsTheSave() async throws {
        let (service, model) = await makeApp()
        let (editor, answer, tasks) = try await saveWithOpenPanel(model)
        answer.yield(try write([("Big.pdf", 25 * 1024 * 1024 + 1), ("A.pdf", 1)]))
        for task in tasks {
            await task.value
        }
        XCTAssertTrue(model.templates.editor === editor)
        XCTAssertEqual(editor.problem, TemplateText.tooLarge)
        XCTAssertTrue(editor.canSave)
        XCTAssertEqual(try service.templates().count, 0)
    }

    /// The dialog is cancelled while its file panel is open: what is chosen
    /// then goes nowhere, not into the next template either.
    func testCancelWithAnOpenFilePanel() async throws {
        let (service, model) = await makeApp()
        let (_, answer, tasks) = try await saveWithOpenPanel(model)
        model.cancelTemplateEditor()
        model.beginAddTemplate()
        let next: TemplateEditorModel = try XCTUnwrap(model.templates.editor)
        answer.yield(try write([("A.pdf", 1)]))
        for task in tasks {
            await task.value
        }
        XCTAssertTrue(model.templates.editor === next)
        XCTAssertEqual(next.files.count, 0)
        XCTAssertEqual(service.templateStore.keptKeys, [])
        XCTAssertEqual(try service.templates().count, 0)
    }

    /// "Attach File" opens no panel while the template is being saved.
    func testNoFilePanelDuringASave() async throws {
        let (service, model) = await makeApp()
        let (editor, hold, tasks) = try await saveWhileAttaching([[("A.pdf", 1)]], service, model)
        var isOpened: Bool = false
        await model.attachTemplateFiles(choosing: {
            isOpened = true
            return []
        })
        XCTAssertFalse(isOpened)
        XCTAssertTrue(editor.isSaving)
        hold.release()
        for task in tasks {
            await task.value
        }
        XCTAssertEqual(model.templates.templates.first?.files.map(\.filename), ["A.pdf"])
    }

    /// One of several files does not fit: a later one that does leaves the message, the next choice clears it.
    func testALaterFileKeepsTheMessageOfAFailedOne() async throws {
        let (_, model) = await makeApp()
        model.beginAddTemplate()
        let editor: TemplateEditorModel = try XCTUnwrap(model.templates.editor)
        await model.attachTemplateFiles(urls: try write([("Big.pdf", 25 * 1024 * 1024 + 1), ("A.pdf", 1)]))
        XCTAssertEqual(editor.files.map(\.filename), ["A.pdf"])
        XCTAssertEqual(editor.problem, TemplateText.tooLarge)
        await model.attachTemplateFiles(urls: [])
        XCTAssertEqual(editor.problem, TemplateText.tooLarge, "the panel's Cancel changes nothing")
        await model.attachTemplateFiles(urls: try write([("B.pdf", 1)]))
        XCTAssertNil(editor.problem)
    }

    /// A file added in a dialog that is then cancelled leaves no copy behind.
    func testCancelledEditorLeavesNoCopies() async throws {
        let (service, model) = await makeApp()
        model.beginAddTemplate()
        await model.attachTemplateFiles(urls: try write([("Price list.pdf", 300)]))
        XCTAssertEqual(service.templateStore.keptKeys.count, 1)
        model.cancelTemplateEditor()
        try await QuickReplyFixtures.waitUntil { service.templateStore.keptKeys.isEmpty }
        XCTAssertEqual(service.templateStore.keptKeys, [])
    }
}

private extension AppModel {
    /// "Attach File" with these files chosen at once.
    ///
    /// - Parameter urls: The files; none for the panel's Cancel.
    func attachTemplateFiles(urls: [URL]) async {
        await attachTemplateFiles(choosing: { urls })
    }
}
