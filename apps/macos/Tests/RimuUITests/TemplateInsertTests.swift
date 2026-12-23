import AppKit
import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Templates while writing: the compose window's menu, inserting with fields
/// and files, "Save as Template…", the palette's "Insert Template…" and the
/// line about a field that was left unfilled.
@MainActor
final class TemplateInsertTests: XCTestCase, SpotlightPicking {
    /// What VoiceOver was told during the test.
    private var announced: [String] = []
    /// The announcer before the test.
    private var savedPost: (@MainActor (String) -> Void)?

    override func setUp() async throws {
        announced = []
        savedPost = Announcer.post
        Announcer.post = { [weak self] text in self?.announced.append(text) }
    }

    override func tearDown() async throws {
        if let savedPost {
            Announcer.post = savedPost
        }
    }

    /// A fake with the account "Gleb Vodovozov" and an inbox.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Gleb Vodovozov")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 12, accountID: 1, name: "Drafts", kind: .drafts)
        return service
    }

    /// A model over a fake, nothing debounced.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model, loaded.
    private func makeModel(_ service: FakeMailService) async -> AppModel {
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            sendSyncDelay: .seconds(3600),
            previewDebounce: .zero,
            autosaveDelay: .seconds(3600)
        )
        await model.loadInitialState()
        return model
    }

    /// Open a new message's draft with a fixed day.
    ///
    /// - Parameter model: The app model.
    /// - Returns: The draft.
    private func newDraft(in model: AppModel) async throws -> ComposeModel {
        await model.perform(.compose)
        let draft: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        _ = model.compose.takePendingOpen()
        model.compose.windowBecameKey(draft.id)
        draft.templates.now = { Date(timeIntervalSince1970: 1_797_336_000) }
        draft.attachmentWarning.debounce = .zero
        draft.attachmentWarning.reducesMotion = { false }
        return draft
    }

    /// Store a template.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - name: Its name.
    ///   - subject: Its subject.
    ///   - text: Its text.
    ///   - files: Its files.
    /// - Returns: The template.
    @discardableResult
    private func store(
        _ service: FakeMailService, _ name: String, subject: String = "", text: String, files: [TemplateFileInfo] = []
    ) throws -> TemplateInfo {
        switch try service.saveTemplate(id: nil, name: name, subject: subject, markdown: text, files: files) {
        case .saved(let template):
            return template
        case .nameTaken, .missing, .emptyName, .tooLarge, .missingFile:
            throw XCTSkip("the fake refused the template")
        }
    }

    // MARK: The editor's insertion

    /// The editor puts an insertion at the cursor, or in place of the selection, as one edit.
    func testInsertionGoesToTheCursorAndReplacesTheSelection() throws {
        let view: MarkdownEditor.MarkdownTextView = MarkdownEditor.MarkdownTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.allowsUndo = true
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.string = "Hello world"

        view.setSelectedRange(NSRange(location: 6, length: 0))
        view.insertMarkdown("big ")
        XCTAssertEqual(view.string, "Hello big world")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 10, length: 0), "the cursor ends after the text")

        view.setSelectedRange(NSRange(location: 6, length: 9))
        view.insertMarkdown("Anna,\n\nThanks.")
        XCTAssertEqual(view.string, "Hello Anna,\n\nThanks.")

        view.string = "Hello world"
        let undo: UndoManager = try XCTUnwrap(view.undoManager)
        undo.removeAllActions()
        view.setSelectedRange(NSRange(location: 6, length: 5))
        view.insertMarkdown("Anna,\n\nThanks.")
        undo.undo()
        XCTAssertEqual(view.string, "Hello world", "one Undo takes the whole template back")
    }

    // MARK: The menu

    /// The menu lists the templates by name over the two commands, opens on its first line and takes the keys.
    func testMenu() async throws {
        let service: FakeMailService = makeService()
        try store(service, "meeting follow-up", text: "Thanks.")
        try store(service, "Intro call", text: "Hi.")
        let model: AppModel = await makeModel(service)
        let draft: ComposeModel = try await newDraft(in: model)

        await draft.toggleTemplatesMenu()

        XCTAssertTrue(draft.templates.isMenuOpen)
        XCTAssertEqual(draft.templates.menuRows.map(\.title), ["Intro call", "meeting follow-up", "", "Save as Template…", "Edit Templates…"])
        XCTAssertEqual(draft.templates.highlighted, draft.templates.choosable.first)
        XCTAssertEqual(draft.handle(.down), .handled)
        XCTAssertEqual(draft.handle(.down), .handled)
        XCTAssertEqual(draft.templates.highlighted, ComposeTemplates.saveAsID, "the arrows skip the separator")
        XCTAssertEqual(draft.handle(.up), .handled)
        XCTAssertEqual(draft.handle(.accept), .handled)
        try await QuickReplyFixtures.waitUntil { draft.pendingInsertion != nil }

        XCTAssertFalse(draft.templates.isMenuOpen)
        XCTAssertEqual(draft.pendingInsertion, "Thanks.")

        await draft.toggleTemplatesMenu()
        XCTAssertEqual(draft.handle(.escape), .handled)
        XCTAssertFalse(draft.templates.isMenuOpen)
    }

    /// With no templates the menu says so above the two commands, and the highlight starts on a command.
    func testEmptyMenu() async throws {
        let model: AppModel = await makeModel(makeService())
        let draft: ComposeModel = try await newDraft(in: model)
        await draft.toggleTemplatesMenu()
        XCTAssertEqual(draft.templates.menuRows.map(\.title), ["No templates yet", "", "Save as Template…", "Edit Templates…"])
        XCTAssertEqual(draft.templates.menuRows.first?.kind, .note)
        XCTAssertEqual(draft.templates.highlighted, ComposeTemplates.saveAsID)
    }

    // MARK: Inserting

    /// The text is handed to the editor; the subject goes in only when the message has none.
    func testSubjectOnlyWhenEmpty() async throws {
        let service: FakeMailService = makeService()
        let template: TemplateInfo = try store(service, "Follow-up", subject: "Notes from our meeting", text: "Thanks.")
        let model: AppModel = await makeModel(service)
        let draft: ComposeModel = try await newDraft(in: model)
        draft.setMarkdown("Above\n\n> quoted\n\n-- \nGleb")

        await draft.insertTemplate(template)

        XCTAssertEqual(draft.pendingInsertion, "Thanks.")
        XCTAssertEqual(draft.draft.markdown, "Above\n\n> quoted\n\n-- \nGleb", "the editor inserts; nothing else is rewritten")
        XCTAssertEqual(draft.draft.subject, "Notes from our meeting")

        draft.insertionHandled()
        draft.setSubject("Mine")
        await draft.insertTemplate(template)
        XCTAssertEqual(draft.draft.subject, "Mine")
    }

    /// Fields are filled at insertion: the person in To, the sender, today.
    func testFieldsAreFilledAtInsertion() async throws {
        let service: FakeMailService = makeService()
        service.setAddressBook([Person(name: "Anna Petrova", email: "anna@petrova.studio")])
        let template: TemplateInfo = try store(
            service, "Intro", subject: "For {first name}",
            text: "Hi {First Name} ({full name}, {email address}),\n\n{my first name} / {my full name}, {date} {unknown}")
        let model: AppModel = await makeModel(service)
        let draft: ComposeModel = try await newDraft(in: model)
        draft.setAddresses(.to, "anna@petrova.studio, bob@example.com")

        await draft.insertTemplate(template)

        let day: String = TemplateFields.dateText(Date(timeIntervalSince1970: 1_797_336_000))
        XCTAssertEqual(
            draft.pendingInsertion,
            "Hi Anna (Anna Petrova, anna@petrova.studio),\n\nGleb / Gleb Vodovozov, \(day) {unknown}")
        XCTAssertEqual(draft.draft.subject, "For Anna")
        XCTAssertFalse(draft.templates.waitsForRecipient)
    }

    /// With nobody in To the fields about that person stay, and are filled when the first person is added.
    func testFieldsAreFilledWhenToGetsItsFirstPerson() async throws {
        let service: FakeMailService = makeService()
        service.setAddressBook([Person(name: "Anna Petrova", email: "anna@petrova.studio")])
        let template: TemplateInfo = try store(
            service, "Intro", subject: "For {first name}", text: "Hi {first name},\n\n{my first name}")
        let model: AppModel = await makeModel(service)
        let draft: ComposeModel = try await newDraft(in: model)

        await draft.insertTemplate(template)

        XCTAssertEqual(draft.pendingInsertion, "Hi {first name},\n\nGleb")
        XCTAssertTrue(draft.templates.waitsForRecipient)
        // The editor's part.
        draft.setMarkdown("Hi {first name},\n\nGleb")
        draft.insertionHandled()

        draft.setAddresses(.to, "anna@petrova.studio")
        try await QuickReplyFixtures.waitUntil { draft.draft.markdown.contains("Anna") }

        XCTAssertEqual(draft.draft.markdown, "Hi Anna,\n\nGleb")
        XCTAssertEqual(draft.draft.subject, "For Anna")
        XCTAssertFalse(draft.templates.waitsForRecipient)
    }

    /// A field the user rewrote before To got a person is left as they wrote it.
    func testEditedFieldIsNotFilledLater() async throws {
        let service: FakeMailService = makeService()
        service.setAddressBook([Person(name: "Anna Petrova", email: "anna@petrova.studio")])
        let template: TemplateInfo = try store(service, "Intro", text: "Hi {first name}, dear {full name}")
        let model: AppModel = await makeModel(service)
        let draft: ComposeModel = try await newDraft(in: model)
        await draft.insertTemplate(template)
        draft.insertionHandled()
        draft.setMarkdown("Hi {first name of yours}, dear {full name}")

        draft.setAddresses(.to, "anna@petrova.studio")
        try await QuickReplyFixtures.waitUntil { draft.draft.markdown.contains("Anna") }

        XCTAssertEqual(draft.draft.markdown, "Hi {first name of yours}, dear Anna Petrova")
    }

    /// Without an inserted template nothing is filled when To gets a person: braces the user typed are theirs.
    func testTypedFieldIsNotFilledWithoutATemplate() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        let draft: ComposeModel = try await newDraft(in: model)
        draft.setMarkdown("Hi {first name}")
        draft.setAddresses(.to, "anna.petrova@example.com")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(draft.draft.markdown, "Hi {first name}")
    }

    /// A template's files are attached, except one already attached with the same name and size.
    func testFilesAreAttachedOnce() async throws {
        let service: FakeMailService = makeService()
        let list: TemplateFileInfo = try service.storeTemplateFile(
            filename: "Price list.pdf", mime: "application/pdf", data: Data(repeating: 1, count: 300))
        let terms: TemplateFileInfo = try service.storeTemplateFile(
            filename: "Terms.pdf", mime: "application/pdf", data: Data(repeating: 2, count: 200))
        let template: TemplateInfo = try store(service, "Prices", text: "See the files.", files: [list, terms])
        let model: AppModel = await makeModel(service)
        let draft: ComposeModel = try await newDraft(in: model)
        draft.attach([
            IncomingFile(filename: "Terms.pdf", mime: "application/pdf", data: Data(repeating: 9, count: 200)),
            IncomingFile(filename: "Price list.pdf", mime: "application/pdf", data: Data(repeating: 9, count: 5)),
        ])

        await draft.insertTemplate(template)

        XCTAssertEqual(draft.draft.attachments.map(\.filename), ["Terms.pdf", "Price list.pdf", "Price list.pdf"])
        XCTAssertEqual(draft.draft.attachments.map(\.data.count), [200, 5, 300], "same name with another size is another file")

        await draft.insertTemplate(template)
        XCTAssertEqual(draft.draft.attachments.count, 3, "a second insertion adds nothing")
    }

    /// Two templates with the same file are inserted while the files are
    /// read, ending in either order: the file is attached once. A file of
    /// the same name and another size is another file.
    func testOverlappingTemplatesAttachAFileOnce() async throws {
        for laterFirst in [false, true] {
            for sameSize in [true, false] {
                let name: String = "later first: \(laterFirst), same size: \(sameSize)"
                let service: FakeMailService = makeService()
                let sizes: [Int] = [200, sameSize ? 200 : 300]
                let templates: [TemplateInfo] = try sizes.enumerated().map { index, size in
                    let file: TemplateFileInfo = try service.storeTemplateFile(
                        filename: "Terms.txt", mime: "text/plain", data: Data(repeating: 1, count: size))
                    return try store(service, "Template \(index)", text: "Text \(index).", files: [file])
                }
                let model: AppModel = await makeModel(service)
                let draft: ComposeModel = try await newDraft(in: model)
                var calls: [HeldCall] = []
                var inserting: [Task<Void, Never>] = []
                for template in templates {
                    let call: HeldCall = HeldCall()
                    service.templateFileHook = { call.wait() }
                    inserting.append(Task { @MainActor in await draft.insertTemplate(template) })
                    try await QuickReplyFixtures.waitUntil { call.isWaiting }
                    calls.append(call)
                }
                for index in laterFirst ? [1, 0] : [0, 1] {
                    calls[index].release()
                    await inserting[index].value
                }

                XCTAssertEqual(
                    draft.draft.attachments.map(\.data.count).sorted(), sameSize ? [200] : [200, 300], name)
                XCTAssertNil(draft.attachmentNotice, name)
            }
        }
    }

    /// One template holds the same file twice: it is attached once. Files
    /// that differ in size or in what they hold are all attached.
    func testATemplatesOwnCopiesAreAttachedOnce() async throws {
        for (other, expected) in [
            (Data(repeating: 1, count: 200), [200]), (Data(repeating: 1, count: 300), [200, 300]),
            (Data(repeating: 2, count: 200), [200, 200]),
        ] {
            let service: FakeMailService = makeService()
            let files: [TemplateFileInfo] = try [Data(repeating: 1, count: 200), other].map {
                try service.storeTemplateFile(filename: "Terms.txt", mime: "text/plain", data: $0)
            }
            let template: TemplateInfo = try store(service, "Terms", text: "See the terms.", files: files)
            let model: AppModel = await makeModel(service)
            let draft: ComposeModel = try await newDraft(in: model)
            await draft.insertTemplate(template)
            XCTAssertEqual(draft.draft.attachments.map(\.data.count), expected)
        }
    }

    /// One template has two files of the same name and size that hold
    /// different text, and one of them cannot be read while a Send waits:
    /// the other one does not stand in for it.
    func testAFileOfTheSameNameDoesNotHideAMissingOne() async throws {
        for lost in [0, 1] {
            let service: FakeMailService = makeService()
            let model: AppModel = await makeModel(service)
            let draft: ComposeModel = try await newDraft(in: model)
            draft.setAddresses(.to, "anna.petrova@example.com")
            draft.setSubject("Terms")
            let files: [TemplateFileInfo] = try ["Details of terms", "DETAILS OF TERMS"].map {
                try service.storeTemplateFile(filename: "Terms.txt", mime: "text/plain", data: Data($0.utf8))
            }
            let template: TemplateInfo = try store(service, "Terms", text: "See the terms.", files: files)
            let held: HeldCall = HeldCall()
            service.templateFileHook = { held.wait() }
            let inserting: Task<Void, Never> = Task { @MainActor in await draft.insertTemplate(template) }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            let text: EditorInsertion = try XCTUnwrap(draft.nextInsertion)
            draft.setMarkdown(draft.draft.markdown + text.text)
            draft.insertionHandled(text.id)
            let sending: Task<Int64?, Never> = Task { @MainActor in await draft.send() }
            try await QuickReplyFixtures.waitUntil { draft.phase == .sending }
            service.templateStore.loseFiles(files[lost].key)
            held.release()
            await inserting.value
            let sent: Int64? = await sending.value

            XCTAssertNil(sent, "\(lost)")
            XCTAssertNotNil(draft.sendError, "\(lost)")
            XCTAssertEqual(draft.draft.attachments.count, 1, "\(lost)")
            XCTAssertTrue(service.sentDrafts.isEmpty, "\(lost)")
        }
    }

    /// The first of two templates with the same file cannot read its copy
    /// while a Send waits. The message goes when the second one brought the
    /// file, and stops with the reason when nothing did.
    func testAFileAnotherTemplateBroughtIsNotMissing() async throws {
        for isBrought in [true, false] {
            let name: String = "brought: \(isBrought)"
            let service: FakeMailService = makeService()
            let model: AppModel = await makeModel(service)
            let draft: ComposeModel = try await newDraft(in: model)
            draft.setAddresses(.to, "anna.petrova@example.com")
            draft.setSubject("Terms")
            let templates: [TemplateInfo] = try [200, isBrought ? 200 : 300].enumerated().map { index, size in
                let file: TemplateFileInfo = try service.storeTemplateFile(
                    filename: "Terms.txt", mime: "text/plain", data: Data(repeating: 1, count: size))
                return try store(service, "Template \(index)", text: "Text \(index).", files: [file])
            }
            let first: HeldCall = HeldCall()
            service.templateFileHook = { first.wait() }
            let failing: Task<Void, Never> = Task { @MainActor in await draft.insertTemplate(templates[0]) }
            try await QuickReplyFixtures.waitUntil { first.isWaiting }
            service.templateFileHook = nil
            await draft.insertTemplate(templates[1])
            while let next = draft.nextInsertion {
                draft.setMarkdown(draft.draft.markdown + next.text)
                draft.insertionHandled(next.id)
            }
            let sending: Task<Int64?, Never> = Task { @MainActor in await draft.send() }
            try await QuickReplyFixtures.waitUntil { draft.phase == .sending }
            service.templateStore.loseFiles()
            first.release()
            await failing.value
            let sent: Int64? = await sending.value

            XCTAssertEqual(sent != nil, isBrought, name)
            XCTAssertEqual(draft.sendError == nil, isBrought, name)
            XCTAssertEqual(draft.draft.attachments.map(\.data.count), isBrought ? [200] : [300], name)
        }
    }

    // MARK: Save as Template…

    /// "Save as Template…" opens the editor in Settings with the user's own text and a new message's subject, without its files.
    func testSaveAsTemplateTakesOwnText() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        let draft: ComposeModel = try await newDraft(in: model)
        draft.setSubject("Price list")
        draft.setMarkdown("Hi,\n\nthe list is attached.\n\nOn Monday Anna wrote:\n> Could you send it?\n\n-- \nGleb")
        draft.attach([IncomingFile(filename: "a.pdf", mime: "application/pdf", data: Data([1]))])

        await draft.chooseTemplatesRow(ComposeTemplates.saveAsID)

        let editor: TemplateEditorModel = try XCTUnwrap(model.templates.editor)
        XCTAssertEqual(editor.title, "New template")
        XCTAssertEqual(editor.markdown, "Hi,\n\nthe list is attached.")
        XCTAssertEqual(editor.subject, "Price list")
        XCTAssertEqual(editor.name, "")
        XCTAssertTrue(editor.files.isEmpty)
        XCTAssertEqual(model.settings.pane, .templates)
    }

    /// From a reply the subject is not taken; a quick reply gives only what was typed in its box.
    func testSaveAsTemplateFromAQuickReply() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.openQuickReply(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Sounds good, see you then.")

        await quick.compose.chooseTemplatesRow(ComposeTemplates.saveAsID)

        XCTAssertEqual(model.templates.editor?.markdown, "Sounds good, see you then.")
        XCTAssertEqual(model.templates.editor?.subject, "")
    }

    /// "Edit Templates…" shows Settings on the Templates page.
    func testEditTemplatesOpensSettings() async throws {
        let model: AppModel = await makeModel(makeService())
        let draft: ComposeModel = try await newDraft(in: model)

        await draft.chooseTemplatesRow(ComposeTemplates.editID)

        XCTAssertEqual(model.settings.pane, .templates)
        XCTAssertNil(model.templates.editor)
    }

    // MARK: The palette

    /// "Insert Template…" is unavailable while nothing is being written.
    func testPaletteEntryNeedsSomethingBeingWritten() async throws {
        let model: AppModel = await makeModel(makeService())
        let entry: PaletteEntry = try XCTUnwrap(model.paletteEntries().first { $0.title == "Insert Template…" })
        XCTAssertNotNil(entry.disabledReason)

        _ = try await newDraft(in: model)

        let enabled: PaletteEntry = try XCTUnwrap(model.paletteEntries().first { $0.title == "Insert Template…" })
        XCTAssertNil(enabled.disabledReason)
    }

    /// The palette lists the templates by name and inserts the chosen one into the compose window used last.
    func testPaletteInsertsIntoTheComposeWindow() async throws {
        let service: FakeMailService = makeService()
        try store(service, "meeting follow-up", text: "Thanks.")
        try store(service, "Intro call", text: "Hi.")
        let model: AppModel = await makeModel(service)
        let draft: ComposeModel = try await newDraft(in: model)
        let entry: PaletteEntry = try XCTUnwrap(model.paletteEntries().first { $0.title == "Insert Template…" })

        await model.startPaletteEntry(entry).value

        XCTAssertTrue(model.palette.isOpen)
        XCTAssertEqual(model.palette.entries.map(\.title), ["Intro call", "meeting follow-up"])
        await model.startPaletteEntry(try XCTUnwrap(model.palette.entries.last)).value
        XCTAssertEqual(draft.pendingInsertion, "Thanks.")
    }

    /// With an open quick reply the template goes into it, filled from the person the reply goes to.
    func testPaletteInsertsIntoTheQuickReply() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let template: TemplateInfo = try store(service, "Thanks", text: "Thank you, {email address}.")
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.openQuickReply(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        let to: String = try XCTUnwrap(TemplateFilling.firstRecipient(in: quick.compose.draft.to)?.address)
        XCTAssertNil(model.paletteEntries().first { $0.title == "Insert Template…" }?.disabledReason)

        await model.startPaletteEntry(try XCTUnwrap(model.paletteEntries().first { $0.title == "Insert Template…" })).value
        XCTAssertEqual(model.palette.entries.map(\.title), ["Thanks"])
        await model.startPaletteEntry(AppModel.templateEntries([template])[0]).value

        XCTAssertEqual(quick.compose.pendingInsertion, "Thank you, \(to).")
    }

    /// A template is chosen in the palette for an open quick reply, and the
    /// mailbox tab comes in front before its task begins: the template goes
    /// into that reply all the same.
    func testATemplateGoesIntoTheReplyItWasChosenFor() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let template: TemplateInfo = try store(service, "Thanks", text: "Thank you.")
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.perform(.openInNewTab)
        await model.openQuickReply(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.tabs.active?.reader.quickReply)
        _ = await quick.compose.loadTemplates()

        let started: Task<Void, Never> = model.startPaletteEntry(AppModel.templateEntries([template])[0])
        model.tabs.selectMailbox()
        await started.value

        XCTAssertEqual(quick.compose.pendingInsertion, "Thank you.")
    }

    /// Quick replies to message 5 and, in the tab in front, to message 1,
    /// each in a tab of its own.
    ///
    /// - Parameter service: The fake.
    /// - Returns: The model and the two replies' texts.
    private func openTwoReplies(_ service: FakeMailService) async throws -> (AppModel, other: ComposeModel, front: ComposeModel) {
        service.addMessages([5], to: 10, read: true)
        service.setThread([5], threadId: 500)
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        var texts: [ComposeModel] = []
        for id: UInt64 in [5, 1] {
            await pick(id, in: model)
            await model.openQuickReply(.reply)
            texts.append(try XCTUnwrap(model.activeReader.quickReply?.compose))
        }
        return (model, texts[0], texts[1])
    }

    /// "Insert Template…" is chosen for one reply, and while the templates
    /// are read the user goes on to another reply, or opens the palette
    /// again, also when that is closed by then: the list does not come up.
    /// When the user stays, or goes on after it, it comes up as before.
    func testALateTemplateListDoesNotComeUpOverALaterChoice() async throws {
        for (later, isCached) in ["pick", "tab", "palette", "palette closed", "nothing"].flatMap({ [($0, false), ($0, true)] }) {
            let name: String = "\(later), the other reply has read its templates: \(isCached)"
            let service: FakeMailService = QuickReplyFixtures.makeService()
            try store(service, "Thanks", text: "Thank you.")
            let (model, other, front): (AppModel, ComposeModel, ComposeModel) = try await openTwoReplies(service)
            if isCached {
                await other.loadTemplates()
            }
            let held: HeldCall = HeldCall()
            service.templateStore.beforeListing { held.wait() }
            let entry: PaletteEntry = try XCTUnwrap(model.paletteEntries().first { $0.action == .listTemplates }, name)
            let started: Task<Void, Never> = model.startPaletteEntry(entry)
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            switch later {
            case "pick":
                await pick(5, in: model)
            case "tab":
                XCTAssertTrue(model.handleTabKey(.select(2)), name)
            case "palette":
                model.openPalette()
            case "palette closed":
                model.openPalette()
                model.palette.close()
            default:
                break
            }
            let shown: [PaletteEntry] = model.palette.entries
            held.release()
            await started.value

            if later == "nothing" {
                XCTAssertEqual(model.palette.entries.map(\.title), ["Thanks"], name)
            } else {
                XCTAssertEqual(model.palette.entries, shown, name)
                XCTAssertEqual(model.palette.isOpen, later == "palette", name)
            }
            XCTAssertNil(model.notice, name)
            XCTAssertNil(other.pendingInsertion, name)
            XCTAssertNil(front.pendingInsertion, name)
        }
    }

    /// The list of templates is shown, and another reply comes in front
    /// that has not read the templates yet: the one chosen goes into it.
    func testATemplateGoesIntoAReplyThatHasNotReadTheTemplates() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        try store(service, "Thanks", text: "Thank you.")
        let (model, other, front): (AppModel, ComposeModel, ComposeModel) = try await openTwoReplies(service)
        await model.startPaletteEntry(try XCTUnwrap(model.paletteEntries().first { $0.action == .listTemplates })).value
        XCTAssertTrue(model.handleTabKey(.select(2)))
        await model.startPaletteEntry(try XCTUnwrap(model.palette.selected)).value

        XCTAssertEqual(other.pendingInsertion, "Thank you.")
        XCTAssertNil(front.pendingInsertion)
    }

    /// The editor makes the insertions a draft waits for.
    ///
    /// - Parameter draft: The draft.
    private func makeInsertions(_ draft: ComposeModel) {
        while let next = draft.nextInsertion {
            draft.setMarkdown(draft.draft.markdown + next.text)
            draft.insertionHandled(next.id)
        }
    }

    /// A template is edited, and its file taken out, before or after the
    /// palette lists it, while another reply comes in front that may have
    /// read an earlier version: the version in the palette is sent, with
    /// that version's files. Another template still has the file.
    func testTheTemplateShownInThePaletteIsTheOneInserted() async throws {
        for (isCached, isEditedBefore) in [(true, true), (false, true), (true, false), (false, false)] {
            let name: String = "read by the reply: \(isCached), edited before the list: \(isEditedBefore)"
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let file: TemplateFileInfo = try service.storeTemplateFile(
                filename: "earlier-note.txt", mime: "text/plain", data: Data("earlier".utf8))
            let old: TemplateInfo = try store(service, "Followup", text: "Old words.", files: [file])
            try store(service, "Second", text: "Second words.", files: [file])
            let (model, other, _): (AppModel, ComposeModel, ComposeModel) = try await openTwoReplies(service)
            if isCached {
                await other.loadTemplates()
            }
            let edit: () throws -> Void = {
                _ = try service.saveTemplate(id: old.id, name: "New note", subject: "", markdown: "New words.", files: [])
            }
            if isEditedBefore {
                try edit()
            }
            await model.startPaletteEntry(try XCTUnwrap(model.paletteEntries().first { $0.action == .listTemplates })).value
            if !isEditedBefore {
                try edit()
            }
            XCTAssertTrue(model.handleTabKey(.select(2)), name)
            let title: String = isEditedBefore ? "New note" : "Followup"
            await model.startPaletteEntry(try XCTUnwrap(model.palette.entries.first { $0.title == title }, name)).value
            makeInsertions(other)
            let id: Int64? = await other.send()

            XCTAssertNotNil(id, name)
            let sent: DraftInfo = try XCTUnwrap(service.sentDrafts.first, name)
            XCTAssertEqual(sent.markdown.contains("New words."), isEditedBefore, name)
            XCTAssertEqual(sent.markdown.contains("Old words."), !isEditedBefore, name)
            XCTAssertEqual(sent.attachments.map(\.data), isEditedBefore ? [] : [Data("earlier".utf8)], name)
        }
    }

    /// Send is pressed right after a template was chosen in the palette for
    /// a reply that has not read the templates: it waits for the text and
    /// the file, and stops with the reason when the file cannot be read.
    func testASendWaitsForATemplateChosenInThePalette() async throws {
        for isLost in [false, true] {
            let name: String = "the file is lost: \(isLost)"
            let service: FakeMailService = QuickReplyFixtures.makeService()
            let file: TemplateFileInfo = try service.storeTemplateFile(
                filename: "Terms.txt", mime: "text/plain", data: Data("terms".utf8))
            try store(service, "Terms", text: "See the terms.", files: [file])
            let (model, other, _): (AppModel, ComposeModel, ComposeModel) = try await openTwoReplies(service)
            await model.startPaletteEntry(try XCTUnwrap(model.paletteEntries().first { $0.action == .listTemplates })).value
            XCTAssertTrue(model.handleTabKey(.select(2)), name)
            let held: HeldCall = HeldCall()
            service.templateStore.beforeListing { held.wait() }
            service.templateFileHook = { held.wait() }
            let inserting: Task<Void, Never> = model.startPaletteEntry(try XCTUnwrap(model.palette.selected, name))
            XCTAssertTrue(other.isAdding, name)
            let sending: Task<Int64?, Never> = Task { @MainActor in await other.send() }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertTrue(service.sentDrafts.isEmpty, name)
            if isLost {
                service.templateStore.loseFiles()
            }
            held.release()
            await inserting.value
            makeInsertions(other)
            let id: Int64? = await sending.value

            XCTAssertEqual(id == nil, isLost, name)
            XCTAssertEqual(other.sendError != nil, isLost, name)
            XCTAssertEqual(service.sentDrafts.map { $0.attachments.map(\.data) }, isLost ? [] : [[Data("terms".utf8)]], name)
            XCTAssertEqual(service.sentDrafts.map { $0.markdown.contains("See the terms.") }, isLost ? [] : [true], name)
        }
    }

    // MARK: The unfilled field

    /// A field left in the user's own text holds Send back once, with its own line; the second press sends.
    func testUnfilledFieldHoldsSendBackOnce() async throws {
        let service: FakeMailService = makeService()
        let model: AppModel = await makeModel(service)
        let draft: ComposeModel = try await newDraft(in: model)
        let clock: AttachmentTestClock = AttachmentTestClock()
        draft.attachmentWarning.now = { clock.instant }
        draft.setAddresses(.to, "info@example.com")
        draft.setSubject("Hello")
        draft.setMarkdown("Hi {First  Name},\n\nsee you.")
        try await QuickReplyFixtures.waitUntil { draft.attachmentWarning.line != nil }
        XCTAssertEqual(draft.attachmentWarning.line, "The message still has {First  Name} in it.")
        XCTAssertEqual(draft.attachmentWarning.sendTitle, "Send")

        _ = await draft.send()

        XCTAssertTrue(service.sentDrafts.isEmpty)
        XCTAssertEqual(draft.attachmentWarning.sendTitle, "Send Anyway")
        XCTAssertEqual(draft.attachmentWarning.effects, 1)
        XCTAssertEqual(announced.last, "The message still has {First  Name} in it.")

        clock.advance(.milliseconds(500))
        _ = await draft.send()
        XCTAssertEqual(service.sentDrafts.count, 1)
    }

    /// The field's line comes before the missing attachment's, shows with the setting off and with a file attached; a field in a quote or in a reply's subject does not count.
    func testFieldComesBeforeTheAttachmentWord() async throws {
        let service: FakeMailService = makeService()
        service.attachmentMentions.findAttached()
        let model: AppModel = await makeModel(service)
        let draft: ComposeModel = try await newDraft(in: model)
        draft.setAddresses(.to, "info@example.com")
        draft.setSubject("For {full name}")
        draft.setMarkdown("The plan is attached.\n\n> Hi {first name}")
        try await QuickReplyFixtures.waitUntil { draft.attachmentWarning.line != nil }
        XCTAssertEqual(draft.attachmentWarning.line, "The message still has {full name} in it.", "a new message's subject counts")

        draft.setSubject("Plan")
        try await QuickReplyFixtures.waitUntil { draft.attachmentWarning.mention != nil }
        XCTAssertEqual(draft.attachmentWarning.line, "You wrote “attached”, but no file is attached.", "a quoted field does not count")

        draft.setMarkdown("The plan is attached, {first name}.")
        try await QuickReplyFixtures.waitUntil { draft.attachmentWarning.mention == nil }
        XCTAssertEqual(draft.attachmentWarning.line, "The message still has {first name} in it.")

        draft.attach([IncomingFile(filename: "a.pdf", mime: "application/pdf", data: Data([1]))])
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(draft.attachmentWarning.line, "The message still has {first name} in it.", "a file does not answer a field")

        draft.setMarkdown("The plan is attached, Anna.")
        try await QuickReplyFixtures.waitUntil { draft.attachmentWarning.line == nil }
        XCTAssertNil(draft.attachmentWarning.line)
    }

    /// The quick reply reads only what was typed in its box, and not the reply's subject.
    func testUnfilledFieldInAQuickReply() async throws {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        let clock: AttachmentTestClock = AttachmentTestClock()
        await model.openQuickReply(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.compose.attachmentWarning.now = { clock.instant }
        quick.compose.attachmentWarning.reducesMotion = { false }
        quick.compose.draft.subject = "Re: {date}"
        quick.setUserText("Thanks, {my first name}")

        await model.sendQuickReply()

        XCTAssertTrue(quick.isOpen)
        XCTAssertEqual(quick.compose.attachmentWarning.line, "The message still has {my first name} in it.")
        XCTAssertEqual(quick.compose.attachmentWarning.sendTitle, "Send Anyway")
        XCTAssertTrue(service.sentDrafts.isEmpty)

        quick.setUserText("Thanks, Gleb")
        clock.advance(.milliseconds(500))
        await model.sendQuickReply()
        XCTAssertEqual(service.sentDrafts.count, 1, "a reply's subject is not the user's own")
    }
}
