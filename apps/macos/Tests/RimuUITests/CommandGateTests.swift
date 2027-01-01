import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// While a question is on a window's screen, or prepared for it, nothing acts
/// on the mail behind it: no command by any way, and no other thing that is
/// offered. Both lists are complete: the commands by their enum, the ways by
/// what the windows' source calls (`testEveryCallOfTheWindowsIsKnown`).
@MainActor
final class CommandGateTests: XCTestCase {
    /// Where a question is.
    private enum Asked: CaseIterable {
        /// Empty Trash is counted for in the main window.
        case prepared
        /// Its question is there.
        case onScreen
        /// The question about a folder is there.
        case folder
        /// A quit asks.
        case quit
        /// Delete for Good is counted for in a message window with the keyboard.
        case preparedInMessageWindow
        /// Its question is there.
        case onScreenInMessageWindow

        /// Whether it is in a message window.
        var isInMessageWindow: Bool {
            switch self {
            case .preparedInMessageWindow, .onScreenInMessageWindow:
                return true
            case .prepared, .onScreen, .folder, .quit:
                return false
            }
        }
    }

    /// The ways to give a command.
    private enum Way: CaseIterable {
        /// A key, a toolbar button or a button of a conversation.
        case start
        /// The menu bar or a key equivalent.
        case menu
        /// The command palette.
        case palette
    }

    /// Give a command.
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - way: How.
    ///   - model: The app.
    private func give(_ command: MailCommand, by way: Way, in model: AppModel) async {
        switch way {
        case .start:
            await model.start(command).value
        case .menu:
            await model.startFromMenu(command)?.value
        case .palette:
            await model.startPaletteEntry(
                PaletteEntry(
                    id: "test", title: "", icon: .mail, shortcut: nil, section: .actions, action: .command(command),
                    disabledReason: nil)
            ).value
        }
    }

    /// Everything a click can start that acts on the mail in a window: the
    /// name of the call and how it is made, what is open first included.
    ///
    /// - Parameter model: The app.
    /// - Returns: The calls.
    private func clicks(in model: AppModel) -> [(name: String, isInMainWindow: Bool, click: () async -> Void)] {
        let row: MessageRow = FakeMailService.row(id: 7, read: true)
        /// The reader in front.
        func shown() -> ReaderModel {
            model.messageWindows.focused?.reader ?? model.reader
        }
        return [
            ("startSnoozing", false, { await model.startSnoozing(until: Date(timeIntervalSince1970: 1_900_000_000)).value }),
            ("startPickingSnoozeTime", false, { await model.startPickingSnoozeTime().value }),
            ("startEmptyingTrash", true, { await model.startEmptyingTrash(.mailboxes([12])).value }),
            ("startUndoFromBar", false, { await model.startUndoFromBar().value }),
            ("startReplying", false, { await model.startReplying(to: 7, in: nil).value }),
            ("startMessageMenu", false, {
                let reader: ReaderModel = shown()
                reader.messageMenu = reader.state.messages.last.map {
                    MessageMenuState(messageID: $0.id, entries: MessageMenu.entries(messageCount: 1))
                }
                await model.startMessageMenu(.showHeaders, in: reader).value
                reader.closeMessageMenu()
            }),
            ("startAnswering", false, { await model.startAnswering(.accepted, for: row, in: shown()).value }),
            ("startUnsubscribing", false, { await model.startUnsubscribing(from: row, in: shown()).value }),
            ("startOutgoingLink", false, { await model.startOutgoingLink(.undo, for: 60).value }),
            ("startStatusLink", true, { await model.startStatusLink(.cancel, for: 60).value }),
            ("startStatusLink", true, { await model.startStatusLink(.edit, for: 60).value }),
            ("startStatusLink", true, { await model.startStatusLink(.sendNow, for: 60).value }),
            ("startStatusLink", true, { await model.startStatusLink(.retry, for: 60).value }),
            ("startRowAccessibilityAction", true, {
                await model.startRowAccessibilityAction(.archive, on: .conversation(8), at: .zero).value
            }),
            ("openRowMenu", true, { model.openRowMenu(.conversation(8), at: .zero) }),
            ("openSmartMailboxMenu", true, { model.openSmartMailboxMenu(.trash, at: .zero) }),
            ("startRowMenu", true, {
                model.rowMenu = RowMenuState(
                    target: .conversation(8), entries: [.item(.archive, enabled: true)], point: .zero, highlighted: nil)
                await model.startRowMenu(model.rowMenuPress(.archive)).value
                model.rowMenu = nil
            }),
            ("startChosenSnooze", true, {
                model.snoozePicker = SnoozePickerState(rows: [row], place: .window, now: Date(), given: nil)
                await model.startChosenSnooze(until: Date(timeIntervalSince1970: 1_900_000_000)).value
                model.snoozePicker = nil
            }),
            ("startRetryingError", false, { await model.startRetryingError().value }),
            ("pressNewFolder", true, { model.pressNewFolder(accountID: 1, menuPoint: .zero) }),
            ("moveLabel", true, { self.label("Bills", in: model).map { model.moveLabel($0, by: .up) } }),
            ("dragLabel", true, { self.dragBills(in: model) }),
            ("dropLabel", true, {
                model.labelDrag.follow(
                    LabelDragModel.Dragged(
                        accountID: 1, path: "Bills", title: "Bills", icon: .tag, mailboxID: 14, delimiter: "/"),
                    to: .zero,
                    drop: .between(LabelGap(parent: nil, after: nil, depth: 0, row: "Acme", edge: .top)))
                await model.dropLabel().value
            }),
        ]
    }

    /// The sidebar's row of a label.
    ///
    /// - Parameters:
    ///   - title: Its name, at the top level.
    ///   - model: The app.
    /// - Returns: The row, if the sidebar has it.
    private func label(_ title: String, in model: AppModel) -> LabelRow? {
        model.sidebar.sections.first.flatMap { model.sidebar.folderRows($0).first { $0.title == title } }
    }

    /// Drag the label "Bills" to just above "Acme", without letting go.
    ///
    /// - Parameter model: The app.
    private func dragBills(in model: AppModel) {
        guard let acme = label("Acme", in: model), let bills = label("Bills", in: model) else {
            return
        }
        let area: LabelDropArea = LabelDropArea(
            rows: [
                LabelDropArea.Row(row: acme, frame: CGRect(x: 0, y: 0, width: 200, height: 28)),
                LabelDropArea.Row(row: bills, frame: CGRect(x: 0, y: 29, width: 200, height: 28)),
            ], header: nil, visible: CGRect(x: 0, y: 0, width: 200, height: 100))
        model.dragLabel(bills, icon: .tag, to: CGPoint(x: 10, y: 2), in: area)
    }

    /// Show what a click needs that would put away something others need.
    ///
    /// - Parameters:
    ///   - name: The call.
    ///   - model: The app.
    private func prepare(_ name: String, in model: AppModel) {
        if name == "startRetryingError" {
            model.showErrorToast(.forwardNotStarted) { model.notice = "retried" }
        }
    }

    /// The app with a question, or without.
    ///
    /// - Parameters:
    ///   - asked: The question; `nil` for none.
    ///   - isInMessageWindow: Whether 31 is open in a window with the keyboard.
    /// - Returns: The fake, the app and what ends the preparation.
    private func makeApp(
        _ asked: Asked?, isInMessageWindow: Bool
    ) async throws -> (FakeMailService, AppModel, () async -> Void) {
        let (service, model) = await CommandOrderFixtures.makeApp(usesLabels: true)
        service.addMailbox(id: 13, accountID: 1, name: "Acme", kind: .folder)
        service.addMailbox(id: 14, accountID: 1, name: "Bills", kind: .folder)
        await model.sidebar.load()
        service.addOutboxEntry(id: 60, accountID: 1, subject: "Waiting", to: [])
        service.setUnsubscribeOffer(
            UnsubscribeOffer(
                sender: "news@northside.example", ownAddress: "w@work.example", method: .oneClick(host: "northside.example"),
                senderVerified: true), for: 7)
        service.setInviteCard(
            RimuUI.InviteCard(
                title: "Review", start: .allDay(year: 2026, month: 12, day: 2), end: nil, organizerName: "Anna Petrova",
                youAreGuest: true, state: .unanswered), for: 7)
        service.setInviteReply(organizer: "Anna Petrova", previous: nil)
        await model.outbox.refresh()
        if isInMessageWindow {
            await model.selectMailbox(12)
            await model.openInWindow(31)
            await model.selectMailbox(10)
        }
        await model.open(9)
        await model.start(.archive).value
        await model.open(7)
        await model.unsubscribe.loadOffer(for: 7)
        await model.invites.loadCard(for: 7)
        if isInMessageWindow {
            model.messageWindows.focus(try XCTUnwrap(model.messageWindows.windows.first).id)
        }
        var asking: Task<Void, Never>?
        switch asked {
        case nil:
            break
        case .prepared, .preparedInMessageWindow:
            service.callHold.holdNext()
            asking = asked == .prepared ? model.startEmptyingTrash(.smart(.trash)) : model.start(.trash)
            try await QuickReplyFixtures.waitUntil { service.callHold.isHolding }
        case .onScreen:
            await model.startEmptyingTrash(.smart(.trash)).value
        case .onScreenInMessageWindow:
            await model.start(.trash).value
        case .folder:
            model.folderDelete = FolderDeleteRequest(
                accountID: 1, mailboxID: 11, path: "Receipts", name: "Receipts", isLabel: false,
                summary: FolderDeleteSummary(conversations: 3, subfolders: [], rules: 0),
                restore: DeletedFolder(
                    accountID: 1, parentID: nil, isTopLevel: true, serverName: "Receipts", path: "Receipts",
                    name: "Receipts", isLabel: false))
        case .quit:
            Task { _ = await model.quitQuestion.ask(QuitQuestion(subject: "Plan", reason: UnsavedReason.diskFull)) }
            try await QuickReplyFixtures.waitUntil { model.quitQuestion.question != nil }
        }
        return (service, model, {
            service.callHold.cancel()
            await asking?.value
            model.quitQuestion.answer(.cancel)
        })
    }

    /// What can be told apart after a click or a command.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - model: The app.
    /// - Returns: The mail, what is on screen, the labels, and every call of the core.
    private func trace(_ service: FakeMailService, _ model: AppModel) -> [String] {
        CommandOrderFixtures.state(service, model) + service.calls
            + ["windows: \(model.messageWindows.windows.count)", "find: \(model.activeReader.find.isOpen)"]
            + ["box: \(model.activeReader.quickReply?.isOpen ?? false)", "asked: \(model.deletion.requests.count)"]
            + ["labels: \(model.sidebar.labelTitles(under: nil, account: 1))", "naming: \(model.folderEdit.edit != nil)"]
            + ["dragged to: \(String(describing: model.labelDrag.drop))"]
    }

    /// No command about mail runs behind a question, by any way, and its
    /// menu item is off; one that needs no mail still runs.
    func testNoCommandActsBehindAQuestion() async throws {
        for asked in Asked.allCases {
            let (service, model, end) = try await makeApp(asked, isInMessageWindow: asked.isInMessageWindow)
            for command in MailCommand.allCases {
                let name: String = "\(asked), \(command)"
                if AppModel.needsNoMail(command) {
                    XCTAssertTrue(model.accepts(command), name)
                    continue
                }
                XCTAssertFalse(model.accepts(command), name)
                XCTAssertFalse(model.menuEnables(command), name)
                for way in Way.allCases where way != .palette || !asked.isInMessageWindow {
                    let before: [String] = trace(service, model)
                    await give(command, by: way, in: model)
                    XCTAssertEqual(trace(service, model), before, "\(name), \(way)")
                }
            }
            await end()
        }
    }

    /// The commands that need no mail, and no other, leave the window as it is.
    func testWhatNeedsNoMail() {
        XCTAssertEqual(
            Set(MailCommand.allCases.filter(AppModel.needsNoMail)), [.compose, .sync, .addAccount, .showActivity])
    }

    /// Nothing clicked acts behind a question. Without one each does something.
    func testNoClickActsBehindAQuestion() async throws {
        let count: Int = clicks(in: try await makeApp(nil, isInMessageWindow: false).1).count
        for index in 0..<count {
            let (service, model, _) = try await makeApp(nil, isInMessageWindow: false)
            let way = clicks(in: model)[index]
            prepare(way.name, in: model)
            let before: [String] = trace(service, model)
            await way.click()
            XCTAssertFalse(trace(service, model) == before, "does nothing at all: \(way.name)")
        }
        for asked in Asked.allCases {
            let (service, model, end) = try await makeApp(asked, isInMessageWindow: asked.isInMessageWindow)
            for way in clicks(in: model) where !asked.isInMessageWindow || !way.isInMainWindow {
                prepare(way.name, in: model)
                let before: [String] = trace(service, model)
                await way.click()
                XCTAssertEqual(
                    trace(service, model).difference(from: before).map(String.init(describing:)), [], "\(asked), \(way.name)")
            }
            await end()
        }
    }

    /// A question in one window leaves the mail in the others alone.
    func testAQuestionIsAboutItsWindowOnly() async throws {
        let (service, model, end) = try await makeApp(.onScreenInMessageWindow, isInMessageWindow: true)
        let window: UUID = try XCTUnwrap(model.messageWindows.focused).id
        model.messageWindows.blur(window)
        XCTAssertTrue(model.menuEnables(.archive))
        await model.startFromMenu(.archive)?.value
        XCTAssertEqual(service.ids(in: 10), [8])
        XCTAssertNotNil(model.deletionRequest(in: .message(window)))
        await model.startEmptyingTrash(.smart(.trash)).value
        XCTAssertFalse(model.menuEnables(.archive))
        model.cancelDeletion(in: .message(window))
        model.messageWindows.focus(window)
        XCTAssertTrue(model.menuEnables(.archive), "the main window's question is not this one's")
        await end()
    }

    /// The menu bar leaves the mail behind a picker or a menu alone too, as the window's keys do.
    func testTheMenuBarActsOnNothingBehindAPicker() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        await model.start(.move).value
        XCTAssertNotNil(model.movePicker)
        XCTAssertFalse(model.menuEnables(.archive))
        await model.startFromMenu(.archive)?.value
        await model.startSnoozing(until: Date(timeIntervalSince1970: 1_900_000_000)).value
        XCTAssertEqual(service.ids(in: 10), [7, 8, 9])
        model.closeMovePicker()
        XCTAssertTrue(model.menuEnables(.archive))
        await model.startFromMenu(.archive)?.value
        XCTAssertEqual(service.ids(in: 10), [8, 9])
    }

    // MARK: The list of ways

    /// What the windows call that goes through the gate.
    private static let gated: Set<String> = [
        "start", "startFromMenu", "menuEnables", "startSnoozing", "startPickingSnoozeTime", "startChosenSnooze",
        "startChoice", "startPaletteEntry", "startEmptyingTrash", "startRowMenu", "openRowMenu", "openFolderMenu",
        "openSavedSearchMenu", "openSmartMailboxMenu", "startRowAccessibilityAction", "startUndoFromBar",
        "startRetryingError", "startUnsubscribing", "startAnswering", "startOutgoingLink", "startStatusLink",
        "startReplying", "startMessageMenu", "beginSavingSearch", "toggleSortMenu", "openSelectedResultInTab", "pressNewFolder", "moveLabel",
        "dragLabel", "dropLabel",
    ]

    /// What the windows call that acts on no mail behind a question, by the reason.
    private static let staying: [String: Set<String>] = [
        "the answer to the question itself": [
            "startConfirmedDeletion", "cancelDeletion", "confirmFolderDelete", "cancelFolderDelete", "answer",
            "handleDeletionKey", "handleFolderDeleteKey", "handleKey", "question", "leaveQuestions",
        ],
        "keys of the window, which its monitor holds back": [
            "handleTabKey", "handleSearchKey", "handleFindKey", "handleQuickReplyKey", "startThreadKey", "usesThreadKey",
            "startOnSearchResults", "suspendsShortcuts", "hasKeysOfItsOwn", "heldKeysState",
        ],
        "chooses what is shown": [
            "startClick", "startChildClick", "startActivating", "startSelecting", "startSavedSearch", "startSorting",
            "startTogglingFilter", "startTogglingThread", "startToggling", "startExpanding", "startShowingHeldMessages",
            "startClearingSearch", "updateSearch", "chooseSearchHint", "clickFilterChip", "removeFilterChip",
            "startOpeningSpotlightItem", "follow", "leaveFind", "rowAppeared",
        ],
        "writes or opens a text of its own": [
            "startOpeningSavedDraft", "openQuickReplyInFullEditor", "chooseQuickReplyMode", "replyToLatestInstead",
            "compose", "sendQuickReply", "discardQuickReply",
            "openPendingMailtoLinks", "currentReply", "loadSavedQuickReply",
            "savedQuickReplyEntry",
        ],
        "copies out of a message": [
            "perform", "saveAttachment", "saveAllAttachments", "stageAttachment", "saveMessage", "showSavedFiles",
            "addInviteToCalendar", "openMessageFile",
        ],
        "an account, a key or a name, not mail": [
            "beginOnboarding", "beginSignInFix", "addSenderKey", "onboardingWindowOpened", "commitFolderEdit",
            "cancelFolderEdit", "commitSavedSearchEdit", "cancelSavedSearchEdit", "saveActivityText",
        ],
        "belongs to a menu that is open": [
            "closeMovePicker", "closeRowMenu", "closeSnoozePicker", "closeSortMenu", "highlightRowMenu", "highlightSort",
            "highlightedRowMenuPress", "moveRowMenuHighlight", "moveSortHighlight", "rowMenuPress",
        ],
        "the app itself": [
            "applyAppearance", "quitWork", "returnedToApp", "receiveMail", "focusRequestHandled", "listKeyboardChanged",
            "trackActivityWindow", "searchCaretMoved", "searchFocusChanged", "dismissNotice", "mainWindowOpened",
            "closeQuickLook", "quickLookWindowClosed",
        ],
        "only tells or loads something": [
            "accountIndex", "accountName", "canManageFolders", "canPerform", "currentTitle", "isDraft", "isMessageFile",
            "isSmartRowSelected", "labelChips", "loadLabels", "loadTrashContents", "outboxPhase", "outgoingImageLoader", "outgoingMessage",
            "outgoingSender", "outgoingStatus", "quickLookFile", "remoteContent", "rowAccessibilityActions", "smartRowCount",
            "subjectInPlaceOfRow", "translation", "translationNote", "unavailableReason",
        ],
    ]

    /// Every call of the app's model in the source of the windows that show
    /// mail is in one of the lists above. A new one has to be put there: one
    /// that acts on mail asks the gate first.
    func testEveryCallOfTheWindowsIsKnown() throws {
        let sources: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/RimuUI")
        let call: Regex<(Substring, Substring)> = #/\bmodel\??\.([a-z]\w*)\(/#.wordBoundaryKind(.simple)
        var found: [String: Set<String>] = [:]
        for folder in ["Views", "App", "Outbox", "Selection", "Activity"] {
            let files: [String] = try FileManager.default.subpathsOfDirectory(
                atPath: sources.appendingPathComponent(folder).path)
            // Snapshot runs show samples; nobody uses them.
            for file in files where file.hasSuffix(".swift") && !file.contains("Snapshot") {
                let text: String = try String(contentsOf: sources.appendingPathComponent("\(folder)/\(file)"), encoding: .utf8)
                for match in text.matches(of: call) {
                    found[String(match.output.1), default: []].insert(file)
                }
            }
        }
        let staying: Set<String> = Self.staying.values.reduce(into: []) { $0.formUnion($1) }
        XCTAssertTrue(Self.gated.isDisjoint(with: staying))
        let known: Set<String> = Self.gated.union(staying)
        for (name, files) in found.sorted(by: { $0.key < $1.key }) where !known.contains(name) {
            XCTFail("\(name) in \(files.sorted()): does it act on mail behind a question?")
        }
        XCTAssertEqual(known.subtracting(found.keys).sorted(), [], "not called any more")
    }
}
