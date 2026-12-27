import Carbon
import RimuCore
import XCTest

@testable import RimuUI

/// Every click and key that opens an editor has the keys at once, before
/// anything it starts has run, and gives them back when nothing opens.
@MainActor
final class EditorOpenersTests: XCTestCase {
    /// A way to open an editor.
    enum Opener: CaseIterable {
        /// `r`.
        case reply
        /// `a`.
        case replyAll
        /// `f`.
        case forward
        /// `c`.
        case compose
        /// Reply in the palette.
        case palette
        /// "Reply to this message" of a pinned header.
        case replyToMessage
        /// Reply in a row's menu, on the open row.
        case menuOpenRow
        /// The same on another row.
        case menuReply
        /// Reply All there.
        case menuReplyAll
        /// Forward there.
        case menuForward
        /// Reply as an accessibility action of a row.
        case accessibility
        /// A click on the header of a draft in the conversation.
        case expandDraft
        /// The same on one that collapses again.
        case toggleDraft
        /// The row of a draft in its mailbox.
        case draftRow
        /// The child row of a draft.
        case draftChildRow
        /// A row of "Drafts on this Mac".
        case savedDraft
        /// Edit on a waiting message in the Outbox.
        case outboxEdit
        /// Undo on a waiting message in its conversation.
        case outgoingUndo
        /// Undo on the bar, of Send.
        case undoBar
        /// Undo with its key, of Send.
        case undoKey
        /// Retry on "Couldn't start forwarding".
        case retryForward
        /// "Full editor" of the reply box.
        case fullEditor
        /// A `mailto:` link.
        case mailto

        /// The call of the core it needs, whose failure keeps the editor away; `nil` when it reads nothing.
        var call: String? {
            switch self {
            case .reply, .palette, .replyToMessage, .menuOpenRow, .menuReply, .menuReplyAll, .accessibility, .replyAll:
                return "replyDraft"
            case .forward, .menuForward, .retryForward:
                return "forwardDraft"
            case .expandDraft, .toggleDraft, .draftRow, .draftChildRow:
                return "draftForMessage"
            case .savedDraft:
                return "loadDraft"
            case .outboxEdit, .outgoingUndo:
                return "outgoingToDraft"
            case .undoBar, .undoKey, .compose, .fullEditor, .mailto:
                return nil
            }
        }
    }

    /// An app with everything an opener needs: 7 is open, its conversation
    /// has the draft 71, 60 waits in the Outbox, and one draft is saved.
    ///
    /// - Parameters:
    ///   - opener: The opener: what has to come before it is done.
    ///   - hasDraft: Whether the core still has a draft for 71.
    /// - Returns: The fake, the app and the saved draft.
    static func makeApp(for opener: Opener, hasDraft: Bool = true) async throws -> (FakeMailService, AppModel, Int64) {
        let (service, model) = await CommandOrderFixtures.makeApp()
        service.addMailbox(id: 13, accountID: 1, name: "Drafts", kind: .drafts)
        service.addMessages([71], to: 13, read: true)
        service.setThread([7, 9, 71], threadId: 700)
        let draft: Int64 = try service.saveDraft(
            draftId: nil,
            draft: DraftInfo(
                accountId: 1, fromAddress: nil, to: ["anna@example.com"], cc: [], bcc: [], subject: "Plan", markdown: "Text",
                inReplyTo: nil, attachments: []))
        if hasDraft {
            service.setDraft(draft, for: 71)
        }
        service.addOutboxEntry(id: 60, accountID: 1, subject: "Waiting", to: [])
        await model.outbox.refresh()
        await model.sidebar.load()
        await model.selectMailbox(13)
        await model.selectMailbox(10)
        await model.refreshDrafts()
        await model.open(7)
        switch opener {
        case .undoBar, .undoKey:
            await model.openQuickReply(.reply)
            let editor: ComposeModel = try XCTUnwrap(model.reader.quickReply?.compose)
            editor.setAddresses(.to, "anna@example.com")
            _ = await editor.send()
            await model.queuedRefreshTask?.value
        case .retryForward:
            service.failForward(with: RimuError.Invalid(message: "refused"))
            await model.start(.forward).value
            service.failForward(with: nil)
            XCTAssertEqual(model.errorToast, .forwardNotStarted)
        case .fullEditor:
            await model.openQuickReply(.reply)
        case .draftRow:
            await model.selectMailbox(13)
        case .draftChildRow:
            await model.select(.smart(.allInboxes))
            await model.toggleThread(7)
        case .expandDraft, .toggleDraft:
            await model.toggleThread(7)
            await model.openChild(row: 7, message: 7)
        case .reply, .replyAll, .forward, .compose, .palette, .replyToMessage, .menuOpenRow, .menuReply, .menuReplyAll,
            .menuForward, .accessibility, .savedDraft, .outboxEdit, .outgoingUndo, .mailto:
            break
        }
        model.editors.giveUp()
        return (service, model, draft)
    }

    /// Click or press it.
    ///
    /// - Parameters:
    ///   - opener: What.
    ///   - model: The app.
    ///   - draft: The saved draft.
    /// - Returns: The task.
    static func start(_ opener: Opener, in model: AppModel, draft: Int64) -> Task<Void, Never> {
        /// Choose an item of a row's menu.
        func choose(_ item: RowMenuItem, on row: UInt64) -> Task<Void, Never> {
            model.rowMenu = RowMenuState(
                target: .conversation(row), entries: [.item(item, enabled: true)], point: .zero, highlighted: nil)
            return model.startRowMenu(model.rowMenuPress(item))
        }
        switch opener {
        case .reply:
            return model.start(.reply)
        case .replyAll:
            return model.start(.replyAll)
        case .forward:
            return model.start(.forward)
        case .compose:
            return model.start(.compose)
        case .palette:
            model.openPalette()
            return model.startPaletteEntry(
                PaletteEntry(
                    id: "reply", title: "Reply", icon: .reply, shortcut: nil, section: .actions, action: .command(.reply),
                    disabledReason: nil))
        case .replyToMessage:
            return model.startReplying(to: 7, in: model.reader)
        case .menuOpenRow:
            return choose(.reply, on: 7)
        case .menuReply:
            return choose(.reply, on: 8)
        case .menuReplyAll:
            return choose(.replyAll, on: 8)
        case .menuForward:
            return choose(.forward, on: 8)
        case .accessibility:
            return model.startRowAccessibilityAction(.reply, on: .conversation(8), at: .zero)
        case .expandDraft:
            return model.startExpanding(71)
        case .toggleDraft:
            return model.startToggling(71)
        case .draftRow:
            return model.startClick(71, .activate)
        case .draftChildRow:
            return model.startChildClick(row: 7, message: 71, .activate)
        case .savedDraft:
            return model.startOpeningSavedDraft(draft)
        case .outboxEdit:
            return model.startStatusLink(.edit, for: 60)
        case .outgoingUndo:
            return model.startOutgoingLink(.undo, for: 60)
        case .undoBar:
            return model.startUndoFromBar()
        case .undoKey:
            return model.start(.undo)
        case .retryForward:
            return model.startRetryingError()
        case .fullEditor:
            model.openQuickReplyInFullEditor()
            return Task {}
        case .mailto:
            model.compose(mailto: MailtoLink(to: ["anna@example.com"], cc: [], bcc: [], subject: "Hi", body: ""))
            return Task {}
        }
    }

    /// Every opener with every editor for replies.
    private static let openersAndEditors: [(Opener, ReplyEditor)] = Opener.allCases.flatMap { opener in
        ReplyEditor.allCases.map { (opener, $0) }
    }

    /// A key right after the click acts on no mail and is kept, also before
    /// the click's task has run, and the editor that opens still has the keys,
    /// whichever is chosen for replies.
    func testEveryOpenerHasTheKeysAtOnce() async throws {
        for (opener, editor) in Self.openersAndEditors {
            let (service, model, draft) = try await Self.makeApp(for: opener)
            model.general.replyEditor = editor
            let inbox: [UInt64] = service.ids(in: 10)
            let task: Task<Void, Never> = Self.start(opener, in: model, draft: draft)
            XCTAssertTrue(model.keepsKeys(of: model.mainWindow), "\(opener)")
            await model.start(.trash).value
            await task.value
            XCTAssertTrue(model.keepsKeys(of: model.mainWindow), "opened: \(opener)")
            XCTAssertTrue(model.reader.quickReply?.isOpen == true || !model.compose.pendingOpen.isEmpty, "\(opener)")
            await model.start(.trash).value
            XCTAssertEqual(service.ids(in: 10), inbox, "\(opener)")
        }
    }

    /// When the core refuses, nothing opens and the keys are the window's again.
    func testEveryOpenerThatFailsGivesTheKeysBack() async throws {
        for (opener, editor) in Self.openersAndEditors {
            guard let call = opener.call else {
                continue
            }
            let (service, model, draft) = try await Self.makeApp(for: opener)
            model.general.replyEditor = editor
            service.failReads(of: [call], with: RimuError.Invalid(message: "refused"))
            let task: Task<Void, Never> = Self.start(opener, in: model, draft: draft)
            XCTAssertTrue(model.keepsKeys(of: model.mainWindow), "\(opener)")
            await task.value
            XCTAssertFalse(model.keepsKeys(of: model.mainWindow), "\(opener)")
            XCTAssertTrue(model.compose.pendingOpen.isEmpty, "\(opener)")
        }
    }

    /// A message that is no draft any more is shown instead: the keys are the
    /// window's as soon as that is known, not once its text is read.
    func testADraftThatIsNoneGivesTheKeysBackBeforeItIsShown() async throws {
        let (_, model, _) = try await Self.makeApp(for: .expandDraft, hasDraft: false)
        let task: Task<Void, Never> = model.startExpanding(71)
        XCTAssertTrue(model.keepsKeys(of: model.mainWindow))
        try await QuickReplyFixtures.waitUntil { !model.keepsKeys(of: model.mainWindow) }
        await task.value
        XCTAssertEqual(model.reader.state.messages.first { $0.id == 71 }?.isExpanded, true)
    }

    // MARK: The source

    /// Everything that opens an editor, or leads to it after a wait.
    private static let opening: Set<String> = [
        "openQuickReply", "openSavedDraft", "reply", "forward", "reopenDraft", "reopenIfDraft", "editOutgoing", "composeNew",
        "openCompose", "showInWindow", "showBox", "showRestoredBox", "restoreDiscardedDraft", "showSendUndone", "takeBack", "retryErrorToast",
        "finishDraft", "undoFromBar", "readSavedDraft", "openBegunAnswer", "continueAnswer", "openAnswer", "present",
        "showAnswerInWindow",
    ]

    /// The same names of something else.
    private static let others: Set<String> = [
        "Model/ComposeModel.swift", "Model/ComposeModel+Drafts.swift", "Model/OutboxPresentation.swift",
    ]

    /// The functions that call one of these, by how the keys are kept meanwhile.
    private static let callers: [String: Set<String>] = [
        "keeps them from the click or key on": [
            "startReplying", "startOpeningSavedDraft", "startStatusLink", "startUndoOutgoing", "startTurning",
            "startRetryingError", "compose", "startUndo",
        ],
        "goes on with what a click or key began": [
            "openQuickReply", "reopen", "reply", "forward", "answer", "openSavedDraft",
            "openBegunAnswer", "continueAnswer", "openAnswer", "present", "showAnswerInWindow",
            "composeNew", "readDraft", "reopenIfDraft", "finishDraft", "finish",
            "openTakenBack", "outcome", "carryOut", "showSendUndone", "restoreDiscardedDraft", "showRestoredBox",
        ],
        "opens by itself, with nobody waiting to type": ["settle", "openLeftDrafts"],
        "the Retry of a toast, begun by startRetryingError": ["reportQuickReplyFailure"],
    ]

    /// A new way to an editor has to say how it keeps the keys: every
    /// function that calls one of `opening` is in one of the lists above.
    func testEveryCallThatOpensAnEditorIsKnown() throws {
        let sources: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/RimuUI")
        let names: String = Self.opening.sorted().joined(separator: "|")
        let call: Regex<AnyRegexOutput> = try Regex("(?:^|[^\\w.]|\\b(?:self|model)\\??\\.)(?:\(names))\\(")
        // Not one inside another function.
        let function: Regex<(Substring, Substring)> = #/^ {4}(?:@?\w+ )*func (\w+)/#
        var found: [String: Set<String>] = [:]
        for file in try FileManager.default.subpathsOfDirectory(atPath: sources.path)
        where file.hasSuffix(".swift") && !file.contains("Snapshot") && !Self.others.contains(file) {
            var enclosing: String = "\(file), outside a function"
            for line in try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8).split(separator: "\n") {
                let code: Substring = line.prefix { $0 != "/" }
                if let match = code.firstMatch(of: function) {
                    enclosing = String(match.output.1)
                } else if code.firstMatch(of: call) != nil {
                    found[enclosing, default: []].insert(file)
                }
            }
        }
        let known: Set<String> = Self.callers.values.reduce(into: []) { $0.formUnion($1) }
        for (name, files) in found.sorted(by: { $0.key < $1.key }) where !known.contains(name) {
            XCTFail("\(name) in \(files.sorted()): who has the keys until the editor is there?")
        }
        XCTAssertEqual(known.subtracting(found.keys).sorted(), [], "opens nothing any more")
    }
}
