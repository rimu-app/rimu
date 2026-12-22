import RimuCore
import XCTest

@testable import RimuUI

/// What Reply and "Reply to the latest instead" answer while the open
/// conversation is refreshed (the reviews of the twenty-seventh to
/// thirty-third reply in docs/outgoing-signing-review.md).
@MainActor
final class RefreshAndReplyTests: XCTestCase {
    /// A fake whose conversation (thread 100) holds the given read
    /// messages, dated in the order of their ids, and a model with it open
    /// on message 2.
    ///
    /// - Parameter ids: The messages; 1 is the list's row.
    /// - Returns: The fake and the model.
    private func makeModel(_ ids: [UInt64]) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", signature: "Gleb")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        for id in ids {
            add(id, read: true, to: service)
        }
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        await model.show(1, markRead: false, child: 2)
        return (service, model)
    }

    /// Put a message into the conversation as its newest.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - read: Whether it is read.
    ///   - service: The fake.
    private func add(_ id: UInt64, read: Bool, to service: FakeMailService) {
        QuickReplyFixtures.add(id, read: read, to: service)
    }

    /// Refresh the open conversation, as a background change does.
    ///
    /// - Parameter model: The model.
    /// - Returns: The refresh, with the messages it expanded.
    private func refresh(_ model: AppModel) -> Task<[UInt64], Never> {
        Task { @MainActor in
            guard let row = model.list.selectedRow else {
                return []
            }
            return await model.reader.reloadThread(row: row).map(\.id)
        }
    }

    /// Two unread messages arrive, and message 2 is selected while the
    /// refresh renders the first of them: the refresh expands nothing
    /// more, and replies go to message 2.
    func testARefreshOvertakenByASelectionExpandsNothingMore() async throws {
        for command in [MailCommand.reply, .replyAll, .forward] {
            let name: String = "\(command)"
            let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
            add(3, read: false, to: service)
            add(4, read: false, to: service)
            let held: HeldCall = HeldCall()
            service.renderHook = { id in
                if id == 3 {
                    held.wait()
                }
            }
            let refreshing: Task<[UInt64], Never> = refresh(model)
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            await model.show(1, markRead: false, child: 2)
            XCTAssertEqual(model.reader.replyTargetID, 2, name)
            held.release()
            let read: [UInt64] = await refreshing.value

            XCTAssertEqual(read, [], name)
            XCTAssertEqual(model.reader.state.messages.filter(\.isExpanded).map(\.id), [2], name)
            XCTAssertEqual(model.reader.replyTargetID, 2, name)
            model.start(command, in: model.reader)
            try await QuickReplyFixtures.waitUntil { model.reader.quickReply != nil }
            let draft: ComposeDraft = try XCTUnwrap(model.reader.quickReply, name).compose.draft
            if command == .forward {
                XCTAssertEqual(draft.forwardOf, 2, name)
                XCTAssertEqual(draft.quoted?.html.contains("Body 2"), true, name)
            } else {
                XCTAssertEqual(draft.info().to, ["sender2@example.com"], name)
                XCTAssertTrue(draft.markdown.contains("> quoted 2"), name)
            }
        }
    }

    /// Two refreshes overlap and a message arrives between them:
    /// whichever ends last, the message is shown and is the target.
    func testAnEarlierRefreshDoesNotReplaceALaterOne() async throws {
        for earlierLast in [true, false] {
            let name: String = "earlier last: \(earlierLast)"
            let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
            let first: HeldCall = HeldCall()
            let second: HeldCall = HeldCall()
            service.threadOutgoingHook = { first.wait() }
            let earlier: Task<[UInt64], Never> = refresh(model)
            try await QuickReplyFixtures.waitUntil { first.isWaiting }
            service.threadOutgoingHook = { second.wait() }
            add(3, read: false, to: service)
            let later: Task<[UInt64], Never> = refresh(model)
            try await QuickReplyFixtures.waitUntil { second.isWaiting }
            if earlierLast {
                second.release()
                _ = await later.value
                XCTAssertEqual(model.reader.replyTargetID, 3, name)
                first.release()
                _ = await earlier.value
            } else {
                first.release()
                _ = await earlier.value
                second.release()
                _ = await later.value
            }

            XCTAssertEqual(model.reader.state.messages.map(\.id), [1, 2, 3], name)
            XCTAssertEqual(model.reader.replyTargetID, 3, name)
        }
    }

    /// A box is open on message 1 while the conversation grows and then
    /// cannot be read: it names no latest message until the conversation
    /// is read again, and keeps its recipients until one is chosen.
    func testAnOpenBoxForgetsTheLatestWhenTheConversationCannotBeRead() async throws {
        let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
        await model.openQuickReply(.reply, to: 1)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertEqual(quick.newestID, 2)
        add(3, read: true, to: service)
        service.threadMessagesHook = { throw RimuError.Storage(message: "disk I/O error") }
        await model.show(1, markRead: false, child: 2)

        XCTAssertNil(quick.newestID)
        XCTAssertFalse(quick.isEarlier)
        await model.replyToLatestInstead()
        XCTAssertEqual(quick.targetID, 1)
        XCTAssertEqual(quick.compose.draft.info().to, ["sender1@example.com"])

        service.threadMessagesHook = nil
        await model.refreshLive()
        XCTAssertEqual(quick.newestID, 3)
        XCTAssertTrue(quick.isEarlier)
        XCTAssertEqual(quick.compose.draft.info().to, ["sender1@example.com"])
        await model.replyToLatestInstead()
        XCTAssertEqual(quick.compose.draft.info().to, ["sender3@example.com"])
    }

    /// A box answers the newest message when a newer one arrives: it
    /// keeps its recipients and offers the newer one.
    func testAnOpenBoxLearnsOfANewerMessage() async throws {
        let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
        await model.openQuickReply(.reply, to: 2)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertFalse(quick.isEarlier)
        add(3, read: true, to: service)
        _ = await refresh(model).value

        XCTAssertEqual(quick.newestID, 3)
        XCTAssertTrue(quick.isEarlier)
        XCTAssertEqual(quick.targetID, 2)
        XCTAssertEqual(quick.compose.draft.info().to, ["sender2@example.com"])
    }

    /// "Reply to the latest instead" is clicked while message 2 is the
    /// newest, and message 3 arrives before the task runs: message 2 is
    /// answered, and only a new click takes message 3. When message 2 is
    /// gone by then, nothing changes.
    func testTheLatestIsTheOneShownAtTheClick() async throws {
        for removed in [false, true] {
            let name: String = "removed: \(removed)"
            let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
            await model.openQuickReply(.reply, to: 1)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            let press: QuickReplyPress = quick.press
            add(3, read: true, to: service)
            if removed {
                service.setThread([2], threadId: 200)
            }
            _ = await refresh(model).value
            XCTAssertEqual(quick.newestID, 3, name)
            await model.replyToLatestInstead(of: press)
            XCTAssertEqual(quick.targetID, removed ? 1 : 2, name)
            XCTAssertEqual(quick.compose.draft.info().to, ["sender\(removed ? 1 : 2)@example.com"], name)

            await model.replyToLatestInstead(of: quick.press)
            XCTAssertEqual(quick.compose.draft.info().to, ["sender3@example.com"], name)
        }
    }

    /// Two unread messages arrive. While the refresh renders the first,
    /// the second is read elsewhere and a later refresh shows that: the
    /// earlier one leaves it collapsed and unmarked, and Reply answers the
    /// first. With no refresh between, or one that changes nothing, both
    /// expand and Reply answers the second.
    func testAnEarlierRefreshExpandsNothingALaterOneShowsAsRead() async throws {
        for between in ["read", "nothing new", "no refresh"] {
            let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
            add(3, read: false, to: service)
            add(4, read: false, to: service)
            let held: HeldCall = HeldCall()
            service.renderHook = { id in
                if id == 3 {
                    held.wait()
                }
            }
            let earlier: Task<[UInt64], Never> = refresh(model)
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            if between == "read" {
                service.updateMessage(4) { $0.isRead = true }
            }
            var marked: [UInt64] = []
            if between != "no refresh" {
                marked = await refresh(model).value
            }
            held.release()
            marked += await earlier.value

            let last: UInt64 = between == "read" ? 3 : 4
            XCTAssertEqual(marked.sorted(), last == 3 ? [3] : [3, 4], between)
            XCTAssertEqual(
                model.reader.state.messages.filter(\.isExpanded).map(\.id), last == 3 ? [2, 3] : [2, 3, 4], between)
            XCTAssertEqual(model.reader.replyTargetID, last, between)
            model.start(.reply, in: model.reader)
            try await QuickReplyFixtures.waitUntil { model.reader.quickReply != nil }
            let draft: ComposeDraft = try XCTUnwrap(model.reader.quickReply).compose.draft
            XCTAssertEqual(draft.info().to, ["sender\(last)@example.com"], between)
            XCTAssertTrue(draft.markdown.contains("> quoted \(last)"), between)
        }
    }

    /// The message clicked with "Reply to the latest instead" leaves the
    /// conversation, or that cannot be read any more, while its draft is
    /// read: the box keeps message 1, and takes a mode chosen meanwhile.
    /// Still shown, it is answered, also when a newer one arrived.
    func testTheClickedMessageMustStillBeShownOnceItsDraftIsRead() async throws {
        for change in ["left", "left, other mode", "not read", "newer"] {
            let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
            await model.openQuickReply(.reply, to: 1)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
            let held: HeldCall = HeldCall()
            service.replyDraftHook = { id in
                if id == 2 {
                    held.wait()
                }
            }
            let press: QuickReplyPress = quick.press
            let choosing: Task<Void, Never> = Task { @MainActor in await model.replyToLatestInstead(of: press) }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            add(3, read: true, to: service)
            var changing: Task<Void, Never>?
            if change == "not read" {
                service.threadMessagesHook = { throw RimuError.Storage(message: "disk I/O error") }
                await model.show(1, markRead: false)
            } else {
                if change != "newer" {
                    service.setThread([2], threadId: 200)
                }
                _ = await refresh(model).value
                XCTAssertEqual(model.reader.state.messages.map(\.id), change == "newer" ? [1, 2, 3] : [1, 3], change)
            }
            if change == "left, other mode" {
                changing = Task { @MainActor in await model.setQuickReplyMode(.replyAll, of: quick.press) }
                try await QuickReplyFixtures.waitUntil { quick.pendingRetarget?.mode == .replyAll }
            }
            held.release()
            await choosing.value
            await changing?.value

            let target: UInt64 = change == "newer" ? 2 : 1
            XCTAssertEqual(quick.targetID, target, change)
            XCTAssertEqual(quick.mode, change == "left, other mode" ? .replyAll : .reply, change)
            XCTAssertNil(quick.pendingRetarget, change)
            XCTAssertTrue(quick.compose.draft.info().to.contains("sender\(target)@example.com"), change)
            XCTAssertFalse(quick.compose.draft.info().to.contains("sender\(3 - target)@example.com"), change)
            XCTAssertTrue(quick.compose.draft.markdown.contains("> quoted \(target)"), change)
        }
    }

    /// "Reply to the latest instead" is clicked for message 3, and the
    /// conversation is loaded again (in its tab for the Spotlight result 1,
    /// in the pane for a click on that message) before, while or after the
    /// message's draft is read: the choice is kept through the load. When
    /// that fails, or message 3 has left, the box keeps message 2.
    func testTheClickedMessageIsKeptThroughALoadOfTheConversation() async throws {
        for (inTab, order) in [true, false].flatMap({ inTab in
            ["draft first", "load first", "clicked before, run while loading"].map { (inTab, $0) }
        }) {
            for change in ["none", "not read", "left"] {
                let name: String = "in a tab: \(inTab), \(order), \(change)"
                let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2, 3])
                if inTab {
                    await model.openInNewTab(1)
                }
                let reader: ReaderModel = model.activeReader
                await model.openQuickReply(.reply, to: 2)
                let quick: QuickReplyModel = try XCTUnwrap(reader.quickReply, name)
                quick.setUserText("For the latest")
                let draft: HeldCall = HeldCall()
                service.replyDraftHook = { id in
                    if id == 3 {
                        draft.wait()
                    }
                }
                let press: QuickReplyPress = quick.press
                let choose: @MainActor () -> Task<Void, Never> = {
                    Task { @MainActor in await model.replyToLatestInstead(of: press) }
                }
                var choosing: Task<Void, Never>?
                if order != "clicked before, run while loading" {
                    choosing = choose()
                    try await QuickReplyFixtures.waitUntil { draft.isWaiting }
                }
                if change == "left" {
                    service.setThread([3], threadId: 200)
                }
                if change == "not read" {
                    service.threadMessagesHook = { throw RimuError.Storage(message: "disk I/O error") }
                }
                let load: HeldCall = HeldCall()
                service.threadOutgoingHook = { load.wait() }
                let opening: Task<Void, Never> = Task { @MainActor in
                    if inTab {
                        await model.openSpotlightItem(SystemSearchIdentifier.make(messageID: 1))
                    } else {
                        await model.show(1, markRead: true, child: 1)
                    }
                }
                try await QuickReplyFixtures.waitUntil { load.isWaiting }
                service.threadOutgoingHook = nil
                XCTAssertTrue(reader.state.messages.isEmpty, name)
                if choosing == nil {
                    choosing = choose()
                    try await QuickReplyFixtures.waitUntil { draft.isWaiting }
                }
                if order == "load first" {
                    load.release()
                    await opening.value
                    draft.release()
                } else {
                    draft.release()
                    // Long enough for what follows the draft; nothing else is held.
                    try await Task.sleep(for: .milliseconds(100))
                    load.release()
                    await opening.value
                }
                await choosing?.value

                let target: UInt64 = change == "none" ? 3 : 2
                XCTAssertTrue(reader.quickReply === quick, name)
                XCTAssertNil(quick.pendingRetarget, name)
                await model.sendQuickReply(quick.press)
                XCTAssertEqual(service.sentDrafts.map(\.to), [["sender\(target)@example.com"]], name)
                XCTAssertEqual(service.sentDrafts.first?.markdown.contains("> quoted \(target)"), true, name)
                XCTAssertEqual(service.sentDrafts.first?.markdown.contains("For the latest"), true, name)
            }
        }
    }

    /// A message arrives after the conversation was read and before it is
    /// shown; the refresh asked for meanwhile is made once it is. After a
    /// switch to another conversation it is not.
    func testARefreshAskedForWhileLoadingIsMadeAfterIt() async throws {
        for switches in [false, true] {
            let name: String = "switches: \(switches)"
            let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
            service.addMessages([9], to: 10, read: true)
            await model.list.reload()
            let held: HeldCall = HeldCall()
            service.threadOutgoingHook = { held.wait() }
            let loading: Task<Void, Never> = Task { @MainActor in await model.show(1, markRead: false, child: 2) }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            add(3, read: true, to: service)
            let refreshed: [UInt64] = await refresh(model).value
            XCTAssertEqual(refreshed, [], name)
            service.threadOutgoingHook = nil
            if switches {
                await model.show(9, markRead: false)
            }
            held.release()
            await loading.value

            XCTAssertEqual(model.reader.state.messages.map(\.id), switches ? [9] : [1, 2, 3], name)
            XCTAssertEqual(model.reader.newestMessageID, switches ? 9 : 3, name)
        }
    }

    /// A newer message arrives while the conversation loads, or while its
    /// bodies are rendered, and the list's row stands for that message
    /// from then on. The live refresh keeps the conversation and its child
    /// selected and shows the message; the link answers it.
    func testALiveRefreshFollowsAConversationWhoseRowChanged() async throws {
        for held in ["loading", "rendering"] {
            let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
            await model.list.expand(1)
            let hold: HeldCall = HeldCall()
            if held == "loading" {
                service.threadOutgoingHook = { hold.wait() }
            } else {
                service.renderHook = { _ in hold.wait() }
            }
            let loading: Task<Void, Never> = Task { @MainActor in await model.show(1, markRead: false, child: 2) }
            try await QuickReplyFixtures.waitUntil { hold.isWaiting }
            add(3, read: true, to: service)
            service.putFirst(3, in: 10)
            service.threadOutgoingHook = nil
            await model.refreshLive()
            XCTAssertEqual(model.list.selection, .child(row: 3, message: 2), held)
            hold.release()
            await loading.value

            XCTAssertEqual(model.reader.state.messages.map(\.id), [1, 2, 3], held)
            guard case .loaded = model.reader.state.messages.first(where: { $0.id == 2 })?.body else {
                return XCTFail("message 2 is not shown: \(held)")
            }
            XCTAssertEqual(model.reader.replyTargetID, 2, held)
            await model.openQuickReply(.reply, to: 1)
            await model.replyToLatestInstead()
            let draft: ComposeDraft = try XCTUnwrap(model.reader.quickReply, held).compose.draft
            XCTAssertEqual(draft.info().to, ["sender3@example.com"], held)
            XCTAssertTrue(draft.markdown.contains("> quoted 3"), held)
        }
    }

    /// The list has no row for the open conversation any more (its
    /// messages are in another mailbox): a live refresh still reads it.
    func testALiveRefreshReadsAConversationThatLeftTheList() async throws {
        let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        add(3, read: true, to: service)
        for id: UInt64 in [1, 2, 3] {
            service.putFirst(id, in: 11)
        }
        await model.refreshLive()

        XCTAssertNil(model.list.selection)
        XCTAssertEqual(model.reader.state.messages.map(\.id), [1, 2, 3])
        XCTAssertEqual(model.reader.newestMessageID, 3)
    }

    /// Message 2 leaves the conversation while its draft is read for the
    /// link: alone, to Trash or Junk, with a newer message arriving, with
    /// every message (the conversation became part of another one, or all
    /// of it is in Trash), in the mailbox and in a tab, and also when
    /// nothing was refreshed. The box keeps message 1 and its text, and an
    /// emptied conversation has no latest message.
    func testAMessageThatLeftIsNotAnsweredWhateverTheReaderShows() async throws {
        for inTab in [false, true] {
            for change in ["left", "trash", "junk", "all in trash", "left, row changed", "emptied"] {
                for refreshes in [false, true] {
                    let name: String = "in a tab: \(inTab), \(change), refreshes: \(refreshes)"
                    let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
                    if inTab {
                        await model.openInNewTab(1)
                        XCTAssertFalse(model.activeReader === model.reader, name)
                    }
                    await model.openQuickReply(.reply, to: 1)
                    let quick: QuickReplyModel = try XCTUnwrap(model.activeReader.quickReply, name)
                    quick.setUserText("For Anna")
                    let held: HeldCall = HeldCall()
                    service.replyDraftHook = { id in
                        if id == 2 {
                            held.wait()
                        }
                    }
                    let press: QuickReplyPress = quick.press
                    let choosing: Task<Void, Never> = Task { @MainActor in await model.replyToLatestInstead(of: press) }
                    try await QuickReplyFixtures.waitUntil { held.isWaiting }
                    if ["trash", "junk", "all in trash"].contains(change) {
                        service.addMailbox(id: 20, accountID: 1, name: change, kind: change == "junk" ? .junk : .trash)
                        service.putFirst(2, in: 20)
                        if change == "all in trash" {
                            service.putFirst(1, in: 20)
                        }
                    } else {
                        service.setThread(change == "emptied" ? [1, 2] : [2], threadId: 200)
                    }
                    if change == "left, row changed" {
                        add(3, read: true, to: service)
                        service.putFirst(3, in: 10)
                    }
                    if refreshes {
                        await model.refreshLive()
                        let shown: [UInt64] =
                            ["emptied", "all in trash"].contains(change)
                            ? [1, 2] : change == "left, row changed" ? [1, 3] : [1]
                        XCTAssertEqual(model.activeReader.state.messages.map(\.id), shown, name)
                        XCTAssertEqual(quick.newestID, change == "all in trash" ? nil : shown.last, name)
                    }
                    held.release()
                    await choosing.value

                    XCTAssertEqual(quick.targetID, 1, name)
                    XCTAssertEqual(quick.compose.draft.info().to, ["sender1@example.com"], name)
                    XCTAssertTrue(quick.compose.draft.markdown.contains("For Anna"), name)
                    XCTAssertTrue(quick.compose.draft.markdown.contains("> quoted 1"), name)
                    XCTAssertTrue(model.activeReader.quickReply === quick, name)
                }
            }
        }
    }

    /// The conversation is opened on message 2, in the mailbox or in a tab,
    /// and that is moved to Trash: it leaves the conversation, and the link
    /// asked for before keeps message 1. Opened from Trash itself, the
    /// conversation keeps both and the link leads to message 2.
    func testAConversationsOwnMessageInTrash() async throws {
        let choices: [Bool] = [false, true]
        for (inTab, fromTrash, refreshes) in choices.flatMap({ inTab in
            choices.flatMap { fromTrash in choices.map { (inTab, fromTrash, $0) } }
        }) {
            let name: String = "in a tab: \(inTab), from Trash: \(fromTrash), refreshes: \(refreshes)"
            let service: FakeMailService = FakeMailService()
            service.addAccount(id: 1, email: "me@example.com", signature: "Gleb")
            service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
            service.addMailbox(id: 20, accountID: 1, name: "Trash", kind: .trash)
            add(1, read: true, to: service)
            add(2, read: true, to: service)
            service.putFirst(1, in: fromTrash ? 20 : 10)
            service.putFirst(2, in: fromTrash ? 20 : 10)
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            await model.selectMailbox(fromTrash ? 20 : 10)
            if inTab {
                await model.openInNewTab(2)
            } else {
                await model.open(2)
            }
            XCTAssertEqual(model.activeReader.state.messages.map(\.id), [1, 2], name)
            await model.openQuickReply(.reply, to: 1)
            let quick: QuickReplyModel = try XCTUnwrap(model.activeReader.quickReply, name)
            quick.setUserText("For Anna")
            let held: HeldCall = HeldCall()
            service.replyDraftHook = { id in
                if id == 2 {
                    held.wait()
                }
            }
            let press: QuickReplyPress = quick.press
            let choosing: Task<Void, Never> = Task { @MainActor in await model.replyToLatestInstead(of: press) }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            if !fromTrash {
                service.putFirst(2, in: 20)
            }
            if refreshes {
                await model.refreshLive()
                XCTAssertEqual(model.activeReader.state.messages.map(\.id), fromTrash ? [1, 2] : [1], name)
            }
            held.release()
            await choosing.value

            XCTAssertEqual(quick.targetID, fromTrash ? 2 : 1, name)
            XCTAssertEqual(quick.compose.draft.info().to, [fromTrash ? "sender2@example.com" : "sender1@example.com"], name)
            XCTAssertTrue(quick.compose.draft.markdown.contains("For Anna"), name)
            XCTAssertTrue(quick.compose.draft.markdown.contains(fromTrash ? "> quoted 2" : "> quoted 1"), name)
        }
    }

    /// The open conversation becomes part of another one and keeps its list
    /// row, seen first by the live refresh or by the one after a sync: the
    /// reader and the box go with it, and Send sends the reply.
    func testAReplyIsSentAfterItsConversationBecamePartOfAnother() async throws {
        for afterSync in [false, true] {
            let name: String = "after a sync: \(afterSync)"
            let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
            await model.openQuickReply(.reply, to: 1)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
            quick.setUserText("For Anna")
            add(3, read: true, to: service)
            service.setThread([1, 2, 3], threadId: 200)
            if afterSync {
                await model.refreshAfterChange()
            } else {
                await model.refreshLive()
            }
            XCTAssertEqual(model.reader.state.row?.threadId, 200, name)
            XCTAssertEqual(model.reader.state.messages.map(\.id), [1, 2, 3], name)
            XCTAssertTrue(model.reader.quickReply === quick, name)
            XCTAssertEqual(quick.newestID, 3, name)
            await model.refreshAfterChange()
            await model.refreshLive()
            await model.sendQuickReply()

            XCTAssertEqual(service.sentDrafts.map(\.to), [["sender1@example.com"]], name)
            XCTAssertEqual(service.sentDrafts.first?.markdown.contains("For Anna"), true, name)
            XCTAssertNil(model.notice, name)
        }
    }

    /// The conversation is open in a tab on message 2, its only expanded
    /// one, and that is moved to Trash. The idle field, Reply, Reply all
    /// and Forward then answer message 1, which is left; a command given
    /// for message 2 before opens nothing.
    func testAFreshReplyAnswersAMessageThatIsLeft() async throws {
        for command in [nil, .reply, .replyAll, .forward] as [MailCommand?] {
            let name: String = command.map { "\($0)" } ?? "idle field"
            let service: FakeMailService = FakeMailService()
            service.addAccount(id: 1, email: "me@example.com", signature: "Gleb")
            service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
            service.addMailbox(id: 20, accountID: 1, name: "Trash", kind: .trash)
            add(1, read: true, to: service)
            add(2, read: true, to: service)
            service.putFirst(2, in: 10)
            let model: AppModel = await QuickReplyFixtures.makeModel(service)
            await model.selectMailbox(10)
            await model.openInNewTab(2)
            let reader: ReaderModel = model.activeReader
            XCTAssertEqual(reader.replyTargetID, 2, name)
            let before: QuickReplyPlace = try XCTUnwrap(model.quickReplyPlace(), name)
            service.putFirst(2, in: 20)
            await model.refreshLive()
            XCTAssertEqual(reader.state.messages.map(\.id), [1], name)
            await model.openQuickReply(.reply, in: before)
            XCTAssertNil(reader.quickReply, name)

            if let command {
                model.start(command, in: reader)
            } else {
                await model.openQuickReply(nil, in: model.quickReplyPlace())
            }
            try await QuickReplyFixtures.waitUntil { reader.quickReply != nil }
            let quick: QuickReplyModel = try XCTUnwrap(reader.quickReply, name)
            XCTAssertEqual(quick.targetID, 1, name)
            if command == .forward {
                XCTAssertEqual(quick.compose.draft.forwardOf, 1, name)
            } else {
                XCTAssertEqual(quick.compose.draft.info().to, ["sender1@example.com"], name)
                XCTAssertTrue(quick.compose.draft.markdown.contains("> quoted 1"), name)
            }
        }
    }

    /// The conversation becomes part of another one while it is opened
    /// again, seen by either refresh: once loaded, the reader and the box
    /// go to that one, and the link leads to its latest message.
    func testAMergeSeenWhileLoadingIsFollowed() async throws {
        for afterSync in [false, true] {
            let name: String = "after a sync: \(afterSync)"
            let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
            await model.openQuickReply(.reply, to: 1)
            let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
            quick.setUserText("For Anna")
            let held: HeldCall = HeldCall()
            service.threadOutgoingHook = { held.wait() }
            let opening: Task<Void, Never> = Task { @MainActor in await model.show(1, markRead: false, child: 2) }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            service.threadOutgoingHook = nil
            add(3, read: true, to: service)
            service.setThread([1, 2, 3], threadId: 200)
            if afterSync {
                await model.refreshAfterChange()
            } else {
                await model.refreshLive()
            }
            held.release()
            await opening.value

            XCTAssertEqual(model.reader.state.row?.threadId, 200, name)
            XCTAssertEqual(model.reader.state.messages.map(\.id), [1, 2, 3], name)
            XCTAssertTrue(model.reader.quickReply === quick, name)
            XCTAssertEqual(quick.threadID, 200, name)
            XCTAssertEqual(quick.newestID, 3, name)
            XCTAssertEqual(quick.targetID, 1, name)
            await model.replyToLatestInstead(of: quick.press)
            XCTAssertEqual(quick.targetID, 3, name)
            XCTAssertEqual(quick.compose.draft.info().to, ["sender3@example.com"], name)
            XCTAssertTrue(quick.compose.draft.markdown.contains("> quoted 3"), name)
            XCTAssertTrue(quick.compose.draft.markdown.contains("For Anna"), name)
        }
    }

    /// A fake with messages 1 and 2 of one conversation in the Inbox (10),
    /// message 2 newest, and with a Trash (20), a Junk (21) and an Archive
    /// (30), and a model that shows the Inbox.
    ///
    /// - Returns: The fake and the model.
    private func makeMailboxes() async -> (FakeMailService, AppModel) {
        await QuickReplyFixtures.makeMailboxes()
    }

    /// Message 1 is in the Archive too, where its conversation is opened in
    /// a tab, and the Inbox copies of both messages are thrown away:
    /// message 2 leaves the conversation, though both have a copy in the
    /// same Trash or Junk. Opened from there, the conversation has both.
    func testASecondCopyInTrashShowsNothingOfTrash() async throws {
        for (thrown, fromThere) in [(20, false), (20, true), (21, false), (21, true)] as [(Int64, Bool)] {
            for refreshes in [false, true] {
                let name: String = "mailbox \(thrown), from there: \(fromThere), refreshes: \(refreshes)"
                let (service, model): (FakeMailService, AppModel) = await makeMailboxes()
                func throwAway() {
                    service.putFirst(1, in: 30)
                    service.addCopy(of: 1, in: thrown)
                    service.putFirst(2, in: thrown)
                }
                service.addCopy(of: 1, in: 30)
                if fromThere {
                    throwAway()
                }
                await model.selectMailbox(fromThere ? thrown : 30)
                await model.openInNewTab(try XCTUnwrap(model.list.rows.first, name).id)
                // The fake's row counts only the messages of its mailbox.
                await model.refreshLive()
                XCTAssertEqual(model.activeReader.state.messages.map(\.id), [1, 2], name)
                await model.openQuickReply(.reply, to: 1)
                let quick: QuickReplyModel = try XCTUnwrap(model.activeReader.quickReply, name)
                let held: HeldCall = HeldCall()
                service.replyDraftHook = { id in
                    if id == 2 {
                        held.wait()
                    }
                }
                let press: QuickReplyPress = quick.press
                let choosing: Task<Void, Never> = Task { @MainActor in await model.replyToLatestInstead(of: press) }
                try await QuickReplyFixtures.waitUntil { held.isWaiting }
                if !fromThere {
                    throwAway()
                }
                if refreshes {
                    await model.refreshLive()
                    XCTAssertEqual(model.activeReader.state.messages.map(\.id), fromThere ? [1, 2] : [1], name)
                }
                held.release()
                await choosing.value

                XCTAssertEqual(quick.targetID, fromThere ? 2 : 1, name)
                XCTAssertEqual(
                    quick.compose.draft.info().to, [fromThere ? "sender2@example.com" : "sender1@example.com"], name)
            }
        }
    }

    /// A reply to message 2 is asked for, with or without a reply to
    /// message 1 being written, and message 2 is thrown away while its
    /// draft is read: no box opens, and the one that is written keeps its
    /// message, quote and text. The reader catches up by itself. When
    /// message 2 stays, it is answered.
    func testAMessageThatLeavesWhileItsDraftIsReadIsNotAnswered() async throws {
        let choices: [Bool] = [false, true]
        for mode in [QuickReplyMode.reply, .replyAll] {
            for (isWritten, leaves, refreshes) in choices.flatMap({ isWritten in
                choices.flatMap { leaves in choices.map { (isWritten, leaves, $0) } }
            }) {
                let name: String = "\(mode), written: \(isWritten), leaves: \(leaves), refreshes: \(refreshes)"
                let (service, model): (FakeMailService, AppModel) = await makeMailboxes()
                await model.openInNewTab(2)
                let reader: ReaderModel = model.activeReader
                if isWritten {
                    await model.openQuickReply(.reply, to: 1)
                    reader.quickReply?.setUserText("For Anna")
                }
                let written: QuickReplyModel? = reader.quickReply
                XCTAssertEqual(written != nil, isWritten, name)
                let held: HeldCall = HeldCall()
                service.replyDraftHook = { id in
                    if id == 2 {
                        held.wait()
                    }
                }
                let asking: Task<Void, Never> = Task { @MainActor in await model.openQuickReply(mode, to: 2) }
                try await QuickReplyFixtures.waitUntil { held.isWaiting }
                if leaves {
                    service.putFirst(2, in: 20)
                }
                if refreshes {
                    await model.refreshLive()
                }
                held.release()
                await asking.value

                XCTAssertTrue(!isWritten || reader.quickReply === written, name)
                if leaves {
                    try await QuickReplyFixtures.waitUntil { reader.state.messages.map(\.id) == [1] }
                    XCTAssertEqual(reader.quickReply?.targetID, isWritten ? 1 : nil, name)
                    XCTAssertEqual(written?.mode ?? .reply, .reply, name)
                    XCTAssertEqual(written?.compose.draft.info().to ?? ["sender1@example.com"], ["sender1@example.com"], name)
                    XCTAssertEqual(written?.compose.draft.markdown.contains("> quoted 1"), isWritten ? true : nil, name)
                } else {
                    XCTAssertEqual(reader.quickReply?.targetID, 2, name)
                    XCTAssertEqual(reader.quickReply?.mode, mode, name)
                    XCTAssertEqual(reader.quickReply?.compose.draft.info().to, ["sender2@example.com"], name)
                }
                XCTAssertEqual(reader.quickReply?.compose.draft.markdown.contains("For Anna"), isWritten ? true : leaves ? nil : false, name)
            }
        }
    }

    /// Message 2 is selected under the row of message 1, and Reply or Reply
    /// all is asked for while the conversation loads, with or without a
    /// reply to message 1 being written. Message 2 is thrown away before
    /// its draft is read, whether the reader had read it or not and
    /// whichever of the two is ready first: it is not answered. When it
    /// stays, or the store cannot say, it is.
    func testAMessageThatLeavesWhileItsConversationLoadsIsNotAnswered() async throws {
        let choices: [Bool] = [false, true]
        for (mode, change) in [QuickReplyMode.reply, .replyAll].flatMap({ mode in
            ["leaves", "stays", "not read"].map { (mode, $0) }
        }) {
            for (isWritten, readerFirst, wasRead, refreshes) in choices.flatMap({ isWritten in
                choices.flatMap { first in choices.flatMap { read in choices.map { (isWritten, first, read, $0) } } }
            }) {
                let name: String =
                    "\(mode), \(change), written: \(isWritten), reader first: \(readerFirst), was read: \(wasRead), refreshes: \(refreshes)"
                let (service, model): (FakeMailService, AppModel) = await makeMailboxes()
                service.putFirst(1, in: 10)
                await model.selectMailbox(10)
                await model.show(1, markRead: false)
                let reader: ReaderModel = model.reader
                if isWritten {
                    await model.openQuickReply(.reply, to: 1)
                    reader.quickReply?.setUserText("For Anna")
                }
                let written: QuickReplyModel? = reader.quickReply
                XCTAssertEqual(written != nil, isWritten, name)
                let load: HeldCall = HeldCall()
                if wasRead {
                    service.threadOutgoingHook = { load.wait() }
                } else {
                    service.threadMessagesHook = { load.wait() }
                }
                let opening: Task<Void, Never> = Task { @MainActor in await model.show(1, markRead: false, child: 2) }
                try await QuickReplyFixtures.waitUntil { load.isWaiting }
                service.threadOutgoingHook = nil
                service.threadMessagesHook = nil
                let draft: HeldCall = HeldCall()
                service.replyDraftHook = { id in
                    if id == 2 {
                        draft.wait()
                    }
                }
                let place: QuickReplyPlace? = model.quickReplyPlace()
                XCTAssertEqual(place?.target, 2, name)
                let asking: Task<Void, Never> = Task { @MainActor in await model.openQuickReply(mode, in: place) }
                try await QuickReplyFixtures.waitUntil { draft.isWaiting }
                if change == "leaves" {
                    service.putFirst(2, in: 20)
                } else if change == "not read" {
                    service.threadMessagesHook = { throw RimuError.Storage(message: "disk I/O error") }
                }
                if refreshes {
                    await model.refreshLive()
                }
                if readerFirst {
                    load.release()
                    await opening.value
                    draft.release()
                    await asking.value
                } else {
                    draft.release()
                    await asking.value
                    load.release()
                    await opening.value
                }

                XCTAssertTrue(!isWritten || reader.quickReply === written, name)
                if change == "leaves" {
                    try await QuickReplyFixtures.waitUntil { reader.state.messages.map(\.id) == [1] }
                    XCTAssertEqual(reader.quickReply?.targetID, isWritten ? 1 : nil, name)
                    XCTAssertEqual(written?.mode ?? .reply, .reply, name)
                    XCTAssertEqual(written?.compose.draft.info().to ?? ["sender1@example.com"], ["sender1@example.com"], name)
                    XCTAssertEqual(written?.compose.draft.markdown.contains("> quoted 1"), isWritten ? true : nil, name)
                } else {
                    let quick: QuickReplyModel = try XCTUnwrap(reader.quickReply, name)
                    XCTAssertEqual(quick.targetID, 2, name)
                    XCTAssertEqual(quick.mode, mode, name)
                    XCTAssertEqual(quick.compose.draft.info().to, ["sender2@example.com"], name)
                    XCTAssertTrue(quick.compose.draft.markdown.contains("> quoted 2"), name)
                }
                XCTAssertEqual(written?.compose.draft.markdown.contains("For Anna"), isWritten ? true : nil, name)
            }
        }
    }

    /// A command is given for message 2 while the conversation loads, and
    /// message 2 is thrown away and the reader shows message 1 alone before
    /// the command's task runs: message 2 is not answered. Given once the
    /// reader is known not to have it, the command answers it.
    func testACommandGivenWhileLoadingDoesNotAnswerAMessageThatLeftBeforeItRan() async throws {
        let choices: [Bool] = [false, true]
        for (mode, isWritten, givenAfter) in [QuickReplyMode.reply, .replyAll, .forward].flatMap({ mode in
            choices.flatMap { isWritten in choices.map { (mode, isWritten, $0) } }
        }) {
            let name: String = "\(mode), written: \(isWritten), given after: \(givenAfter)"
            let (service, model): (FakeMailService, AppModel) = await makeMailboxes()
            service.putFirst(1, in: 10)
            await model.selectMailbox(10)
            await model.show(1, markRead: false)
            let reader: ReaderModel = model.reader
            if isWritten {
                await model.openQuickReply(.reply, to: 1)
                reader.quickReply?.setUserText("For Anna")
            }
            let written: QuickReplyModel? = reader.quickReply
            let load: HeldCall = HeldCall()
            service.threadMessagesHook = { load.wait() }
            let opening: Task<Void, Never> = Task { @MainActor in await model.show(1, markRead: false, child: 2) }
            try await QuickReplyFixtures.waitUntil { load.isWaiting }
            service.threadMessagesHook = nil
            let before: QuickReplyPlace? = model.quickReplyPlace()
            service.putFirst(2, in: 20)
            load.release()
            await opening.value
            XCTAssertEqual(reader.state.messages.map(\.id), [1], name)
            let place: QuickReplyPlace = try XCTUnwrap(givenAfter ? model.quickReplyPlace() : before, name)
            XCTAssertEqual(place.target, 2, name)
            await model.openQuickReply(mode, in: place)

            XCTAssertTrue(!isWritten || reader.quickReply === written, name)
            let quick: QuickReplyModel? = reader.quickReply
            XCTAssertEqual(quick?.targetID, givenAfter ? 2 : isWritten ? 1 : nil, name)
            if givenAfter {
                XCTAssertEqual(quick?.mode, mode, name)
            } else if isWritten {
                XCTAssertEqual(quick?.mode, .reply, name)
                XCTAssertEqual(quick?.compose.draft.info().to, ["sender1@example.com"], name)
                XCTAssertEqual(quick?.compose.draft.markdown.contains("> quoted 1"), true, name)
            }
            XCTAssertEqual(written?.compose.draft.markdown.contains("For Anna"), isWritten ? true : nil, name)
        }
    }

    /// Message 2 is a search hit opened from the Inbox, and it is moved to
    /// Trash or Junk, which its row names from then on: it leaves the
    /// conversation, and "Reply to the latest instead" asked for before
    /// keeps message 1. Opened again from where it is now, from there or as
    /// a hit, the conversation shows it, and the reply is kept.
    func testAThrownAwaySearchHitLeavesTheConversationOpenedFromTheInbox() async throws {
        for (thrown, place) in [20, 21].flatMap({ thrown in OpeningPlace.allCases.map { (Int64(thrown), $0) } }) {
            for fromSearch in [false, true] {
                let name: String = "mailbox \(thrown), \(place), again from the search: \(fromSearch)"
                let (service, model): (FakeMailService, AppModel) = await makeMailboxes()
                service.setSearchHits("in:all tomorrow", [2])
                await model.applySearch("in:all tomorrow")
                let reader: ReaderModel = try await QuickReplyFixtures.open(2, in: place, of: model)
                XCTAssertEqual(reader.state.messages.map(\.id), [1, 2], name)
                await model.openQuickReply(.reply, to: 1)
                let quick: QuickReplyModel = try XCTUnwrap(reader.quickReply, name)
                quick.setUserText("For Anna")
                let held: HeldCall = HeldCall()
                service.replyDraftHook = { id in
                    if id == 2 {
                        held.wait()
                    }
                }
                let press: QuickReplyPress = quick.press
                let choosing: Task<Void, Never> = Task { @MainActor in await model.replyToLatestInstead(of: press) }
                try await QuickReplyFixtures.waitUntil { held.isWaiting }
                service.putFirst(2, in: thrown)
                await model.refreshLive()
                XCTAssertEqual(model.list.rows.first?.mailboxId, thrown, name)
                XCTAssertEqual(reader.state.messages.map(\.id), [1], name)
                held.release()
                await choosing.value

                XCTAssertEqual(quick.targetID, 1, name)
                XCTAssertEqual(quick.compose.draft.info().to, ["sender1@example.com"], name)
                XCTAssertTrue(quick.compose.draft.markdown.contains("> quoted 1"), name)
                XCTAssertTrue(quick.compose.draft.markdown.contains("For Anna"), name)
                if place == .pane {
                    // Actions still go through the mailbox it is in now.
                    XCTAssertEqual(model.actionRow?.mailboxId, thrown, name)
                }

                if fromSearch {
                    await model.applySearch("in:all tomorrow")
                } else {
                    await model.selectMailbox(thrown)
                }
                let again: ReaderModel = try await QuickReplyFixtures.open(2, in: place, of: model)
                XCTAssertTrue(again === reader, name)
                XCTAssertEqual(reader.replyTargetID, 2, name)
                // The fake's row counts only the messages of its mailbox.
                await model.refreshLive()
                XCTAssertEqual(reader.state.messages.map(\.id), [1, 2], name)
                if place != .pane {
                    XCTAssertTrue(reader.quickReply === quick, name)
                    XCTAssertTrue(quick.compose.draft.markdown.contains("For Anna"), name)
                    XCTAssertEqual(quick.compose.draft.info().to, ["sender1@example.com"], name)
                }
                await model.selectMailbox(10)
                let fromInbox: ReaderModel = try await QuickReplyFixtures.open(1, in: place, of: model)
                XCTAssertTrue(fromInbox === reader, name)
                XCTAssertEqual(reader.state.messages.map(\.id), [1], name)
            }
        }
    }

    /// A conversation is opened from a row with no known mailbox (its move
    /// waits for the server): the first one that becomes known is the one
    /// it was opened from.
    func testTheFirstKnownMailboxCountsAsTheOneOpenedFrom() async throws {
        let (service, model): (FakeMailService, AppModel) = await makeMailboxes()
        var row: MessageRow = try XCTUnwrap(model.list.rows.first)
        row.mailboxId = nil
        let reader: ReaderModel = ReaderModel(service: service)
        await reader.show(row, conversation: true, expanding: 2)
        XCTAssertEqual(reader.state.messages.map(\.id), [1, 2])
        for mailbox in [Int64(10), 20] {
            service.putFirst(2, in: mailbox)
            row.mailboxId = mailbox
            await reader.reloadThread(row: row)
            XCTAssertEqual(reader.state.messages.map(\.id), mailbox == 10 ? [1, 2] : [1])
            XCTAssertEqual(reader.state.row?.mailboxId, mailbox)
        }
    }

    /// Message 2, the one expanded, is thrown away, and the only refresh is
    /// the one after a sync: the conversation open in the mailbox or in a
    /// tab is read again, and a reply answers message 1.
    func testTheRefreshAfterASyncReadsTheOpenConversations() async throws {
        for inTab in [false, true] {
            let name: String = "in a tab: \(inTab)"
            let (service, model): (FakeMailService, AppModel) = await makeMailboxes()
            if inTab {
                await model.openInNewTab(2)
            } else {
                await model.open(2)
            }
            let reader: ReaderModel = model.activeReader
            XCTAssertEqual(reader.replyTargetID, 2, name)
            service.putFirst(2, in: 20)
            await model.refreshAfterChange()

            XCTAssertEqual(reader.state.messages.map(\.id), [1], name)
            await model.openQuickReply(nil, in: model.quickReplyPlace())
            let quick: QuickReplyModel = try XCTUnwrap(reader.quickReply, name)
            XCTAssertEqual(quick.targetID, 1, name)
            XCTAssertEqual(quick.compose.draft.info().to, ["sender1@example.com"], name)
            XCTAssertTrue(quick.compose.draft.markdown.contains("> quoted 1"), name)
        }
    }

    /// While the conversation loads it becomes part of another one, and
    /// then a message arrives there that the list's row stands for: the
    /// refresh for the second change does not undo the first.
    func testASecondRefreshKeepsAMergeSeenWhileLoading() async throws {
        for firstAfterSync in [false, true] {
            for secondAfterSync in [false, true] {
                let name: String = "after a sync: \(firstAfterSync), \(secondAfterSync)"
                let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
                await model.openQuickReply(.reply, to: 1)
                let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply, name)
                quick.setUserText("For Anna")
                let held: HeldCall = HeldCall()
                service.threadOutgoingHook = { held.wait() }
                let opening: Task<Void, Never> = Task { @MainActor in await model.show(1, markRead: false, child: 2) }
                try await QuickReplyFixtures.waitUntil { held.isWaiting }
                service.threadOutgoingHook = nil
                add(3, read: true, to: service)
                service.setThread([1, 2, 3], threadId: 200)
                await firstAfterSync ? model.refreshAfterChange() : model.refreshLive()
                add(4, read: true, to: service)
                service.setThread([4], threadId: 200)
                service.putFirst(4, in: 10)
                await secondAfterSync ? model.refreshAfterChange() : model.refreshLive()
                held.release()
                await opening.value

                XCTAssertEqual(model.list.selectedRow?.id, 4, name)
                XCTAssertEqual(model.reader.state.row?.id, 4, name)
                XCTAssertEqual(model.reader.state.row?.threadId, 200, name)
                XCTAssertEqual(model.reader.state.messages.map(\.id), [1, 2, 3, 4], name)
                XCTAssertTrue(model.reader.quickReply === quick, name)
                XCTAssertEqual(quick.threadID, 200, name)
                await model.replyToLatestInstead(of: quick.press)
                XCTAssertEqual(quick.compose.draft.info().to, ["sender4@example.com"], name)
                XCTAssertTrue(quick.compose.draft.markdown.contains("For Anna"), name)
            }
        }
    }

    /// The conversation open in a tab becomes part of another one: the tab
    /// goes with it by its message, though it has no row in the list.
    func testATabFollowsItsConversation() async throws {
        let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
        await model.openInNewTab(1)
        await model.openQuickReply(.reply, to: 1)
        let quick: QuickReplyModel = try XCTUnwrap(model.activeReader.quickReply)
        add(3, read: true, to: service)
        service.setThread([1, 2, 3], threadId: 200)
        await model.refreshAfterChange()

        XCTAssertEqual(model.activeReader.state.messages.map(\.id), [1, 2, 3])
        XCTAssertTrue(model.activeReader.quickReply === quick)
        XCTAssertEqual(quick.newestID, 3)
        await model.sendQuickReply()
        XCTAssertEqual(service.sentDrafts.map(\.to), [["sender1@example.com"]])
    }

    /// The conversation open in a tab or window becomes part of another
    /// one, and its row is opened there again, twice, or a message of it is
    /// picked in Spotlight: the same tab or window shows it, with the reply
    /// being written.
    func testAConversationThatBecamePartOfAnotherIsOpenedInItsOwnTabAgain() async throws {
        for place in [OpeningPlace.tab, .window] {
            for afterSync in [false, true] {
                let name: String = "\(place), after a sync: \(afterSync)"
                let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
                let reader: ReaderModel = try await QuickReplyFixtures.open(1, in: place, of: model)
                await model.openQuickReply(.reply, to: 1)
                let quick: QuickReplyModel = try XCTUnwrap(reader.quickReply, name)
                quick.setUserText("For Anna")
                add(3, read: true, to: service)
                service.setThread([1, 2, 3], threadId: 200)
                await afterSync ? model.refreshAfterChange() : model.refreshLive()
                XCTAssertEqual(reader.state.row?.threadId, 200, name)
                for _ in 0..<2 {
                    model.tabs.selectMailbox()
                    let row: UInt64 = try XCTUnwrap(model.list.rows.first, name).id
                    let again: ReaderModel = try await QuickReplyFixtures.open(row, in: place, of: model)
                    XCTAssertTrue(again === reader, name)
                }
                if place == .tab {
                    model.tabs.selectMailbox()
                    await model.openSpotlightItem(SystemSearchIdentifier.make(messageID: 3))
                    XCTAssertEqual(model.tabs.tabs.count, 1, name)
                    XCTAssertTrue(model.activeReader === reader, name)
                }

                XCTAssertTrue(reader.quickReply === quick, name)
                XCTAssertTrue(quick.isOpen, name)
                XCTAssertTrue(quick.compose.draft.markdown.contains("For Anna"), name)
                XCTAssertEqual(quick.compose.draft.info().to, ["sender1@example.com"], name)
                XCTAssertNil(model.tabs.tab(forThread: 100), name)
                XCTAssertNil(model.messageWindows.window(forThread: 100), name)
            }
        }
    }

    /// The conversation becomes part of another one while its tab or
    /// window still loads: opened again meanwhile, it is that one's.
    func testAConversationMergedWhileItsTabLoadsIsOpenedThereAgain() async throws {
        for place in [OpeningPlace.tab, .window] {
            let (service, model): (FakeMailService, AppModel) = await makeModel([1, 2])
            let held: HeldCall = HeldCall()
            service.threadOutgoingHook = { held.wait() }
            let opening: Task<Void, Never> = Task { @MainActor in
                await place == .tab ? model.openInNewTab(1) : model.openInWindow(1)
            }
            try await QuickReplyFixtures.waitUntil { held.isWaiting }
            service.threadOutgoingHook = nil
            add(3, read: true, to: service)
            service.setThread([1, 2, 3], threadId: 200)
            await model.refreshLive()
            let again: ReaderModel = try await QuickReplyFixtures.open(try XCTUnwrap(model.list.rows.first).id, in: place, of: model)
            held.release()
            await opening.value

            XCTAssertEqual(again.state.messages.map(\.id), [1, 2, 3], "\(place)")
            XCTAssertEqual(model.conversationTabs.count, 1, "\(place)")
        }
    }

    /// A reply to message 2, or a forward of it to Anna, is switched to
    /// another mode, in the mode menu or with a command, and message 2 is
    /// thrown away while its draft is read, or between the choice and its
    /// task: the box keeps its mode, address and quote, and is sent as it
    /// shows. When message 2 stays, when the store cannot say, and when it
    /// was known to be gone at the choice, the mode changes.
    func testAChangeOfModeIsDroppedWhenItsMessageLeavesMeanwhile() async throws {
        let choices: [Bool] = [false, true]
        let modes: [(QuickReplyMode, QuickReplyMode)] = [(.forward, .reply), (.forward, .replyAll), (.reply, .replyAll)]
        for (start, wanted) in modes {
            for (change, byCommand, refreshes) in ["leaves", "leaves before the task", "stays", "not read", "was gone"].flatMap({ change in
                choices.flatMap { command in choices.map { (change, command, $0) } }
            }) where !(change == "was gone" && byCommand) {
                let name: String = "\(start) to \(wanted), \(change), by command: \(byCommand), refreshes: \(refreshes)"
                let (service, model): (FakeMailService, AppModel) = await makeMailboxes()
                await model.open(2)
                let reader: ReaderModel = model.reader
                await model.openQuickReply(start, to: 2)
                let quick: QuickReplyModel = try XCTUnwrap(reader.quickReply, name)
                quick.setUserText("For Anna")
                quick.compose.draft.to = "anna@example.com"
                if change == "was gone" {
                    service.putFirst(2, in: 20)
                    await model.refreshLive()
                    XCTAssertEqual(reader.state.messages.map(\.id), [1], name)
                }
                let before: ComposeDraft = quick.compose.draft
                let held: HeldCall = HeldCall()
                service.replyDraftHook = { id in
                    if id == 2 {
                        held.wait()
                    }
                }
                var place: QuickReplyPlace = try XCTUnwrap(model.quickReplyPlace(), name)
                // The command is one for the message the box answers.
                place.target = 2
                let press: QuickReplyPress = quick.press
                let leaves: Bool = change.hasPrefix("leaves")
                if change == "leaves before the task" {
                    service.putFirst(2, in: 20)
                    if refreshes {
                        await model.refreshLive()
                    }
                }
                let choosing: Task<Void, Never> = Task { @MainActor in
                    if byCommand {
                        await model.openQuickReply(wanted, to: 2, in: place)
                    } else {
                        await model.chooseQuickReplyMode(wanted, of: press)
                    }
                }
                let isGivenUp: Bool = byCommand && refreshes && change == "leaves before the task"
                if !isGivenUp {
                    try await QuickReplyFixtures.waitUntil { held.isWaiting }
                }
                if change == "leaves" {
                    service.putFirst(2, in: 20)
                } else if change == "not read" {
                    service.threadMessagesHook = { throw RimuError.Storage(message: "disk I/O error") }
                }
                if refreshes {
                    await model.refreshLive()
                }
                held.release()
                await choosing.value

                XCTAssertTrue(reader.quickReply === quick, name)
                XCTAssertNil(quick.pendingRetarget, name)
                XCTAssertEqual(quick.targetID, 2, name)
                XCTAssertTrue(quick.compose.draft.markdown.contains("For Anna"), name)
                if leaves {
                    XCTAssertEqual(quick.mode, start, name)
                    XCTAssertEqual(quick.compose.draft.to, before.to, name)
                    XCTAssertEqual(quick.compose.draft.markdown, before.markdown, name)
                    XCTAssertEqual(quick.compose.draft.forwardOf, before.forwardOf, name)
                    try await QuickReplyFixtures.waitUntil { reader.state.messages.map(\.id) == [1] }
                } else {
                    XCTAssertEqual(quick.mode, wanted, name)
                }
                await model.sendQuickReply(quick.press)
                let sent: DraftInfo = try XCTUnwrap(service.sentDrafts.first, name)
                XCTAssertEqual(sent.to, [leaves ? "anna@example.com" : "sender2@example.com"], name)
                XCTAssertTrue(sent.markdown.contains("For Anna"), name)
            }
        }
    }
}
