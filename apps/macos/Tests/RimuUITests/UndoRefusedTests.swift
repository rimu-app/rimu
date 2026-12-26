import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// An Undo that takes nothing back, or not all of it: what was given after it
/// is dropped, and why it did not work stays on screen.
@MainActor
final class UndoRefusedTests: XCTestCase {
    /// What is not taken back, and why.
    private enum Refused: String, CaseIterable {
        case moveTooLate, moveFailed, conversationTooLate, conversationFailed, flagTooLate, flagFailed
        case batchTooLate, batchFailed, deletedForGoodTooLate, deletedForGoodFailed
        case sendTooLate, scheduledSendTooLate, scheduledSendGone, unsubscribeTooLate, inviteTooLate, inviteFailed
        case remoteSender, senderBlock, senderAddress, outgoingCancelled, draftDiscarded
        case theme, rule, template, savedSearch, snooze, unsnooze, folderCreated
    }

    /// Any error of the core.
    private let failure: RimuError = RimuError.Storage(message: "no such table")

    /// Offer something that can not be taken back.
    ///
    /// - Parameters:
    ///   - refused: What, and why.
    ///   - service: The fake.
    ///   - model: The app.
    /// - Returns: The offer's kind; `nil` when the app offered it itself.
    private func prepare(_ refused: Refused, _ service: FakeMailService, _ model: AppModel) async throws -> UndoOffer.Kind? {
        switch refused {
        case .moveTooLate:
            return .move(.single(999), messageID: 7)
        case .moveFailed:
            service.failUndo(failure)
            return .move(.single(999), messageID: 7)
        case .conversationTooLate:
            return .move(.group([998, 999]), messageID: 7)
        case .conversationFailed:
            service.failUndo(failure)
            return .move(.group([998, 999]), messageID: 7)
        case .flagTooLate:
            return .flag(.single(999), messageID: 7)
        case .flagFailed:
            service.failUndo(failure)
            return .flag(.group([999]), messageID: 7)
        case .batchTooLate:
            return .markedAllRead(batchID: 999, accountIDs: [1])
        case .batchFailed:
            service.batches.fail(with: failure)
            return .markedAllRead(batchID: 999, accountIDs: [1])
        case .deletedForGoodTooLate:
            return .deletedForGood(batchID: 999, messageID: 31, accountIDs: [1])
        case .deletedForGoodFailed:
            service.batches.fail(with: failure)
            return .deletedForGood(batchID: 999, messageID: 31, accountIDs: [1])
        case .sendTooLate:
            await model.start(.compose).value
            let draft: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
            CommandOrderFixtures.returnFromWindows(in: model)
            draft.setAddresses(.to, "anna@example.com")
            draft.setSubject("Hi")
            let sent: Int64? = await draft.send()
            await model.queuedRefreshTask?.value
            service.markOutgoing(try XCTUnwrap(sent), as: .sending)
            return nil
        case .scheduledSendTooLate:
            service.addOutboxEntry(id: 60, accountID: 1, subject: "Later", to: [])
            return .scheduledSend(outboxID: 999)
        case .scheduledSendGone:
            return .scheduledSend(outboxID: 999)
        case .unsubscribeTooLate:
            return .unsubscribeEmail(outboxID: 999, sender: "list@example.com")
        case .inviteTooLate:
            return .inviteAnswer(outboxID: 999, messageID: 7, previous: nil)
        case .inviteFailed:
            service.failInviteUndo(with: failure)
            return .inviteAnswer(outboxID: 999, messageID: 7, previous: nil)
        case .remoteSender:
            service.failRemoteSender(with: failure)
            return .remoteSender(address: "list@example.com")
        case .senderBlock:
            service.failBlockedSenders(with: failure)
            return .senderBlock(address: "list@example.com", wasBlocked: true, inSettings: false)
        case .senderAddress:
            service.addSenderAddressError = failure
            return .senderAddress(
                accountID: 1,
                removed: SenderAddressInfo(email: "alias@example.com", displayName: "", isMain: false, isDefault: false))
        case .outgoingCancelled:
            return .outgoingCancelled(draftID: 999, accountID: 1)
        case .draftDiscarded:
            return .draftDiscarded(draftID: UUID())
        case .theme:
            let arctic: Theme = BuiltInThemes.arctic
            return .themeRemoved(
                RemovedTheme(
                    theme: Theme(name: "Mine", light: arctic.light, dark: arctic.dark, origin: .imported(fileName: "1-mine.json")),
                    data: Data(), wasSelected: false))
        case .rule:
            service.ruleStore.failSave(with: failure)
            return .ruleRemoved(
                RemovedRule(
                    rule: RuleInfo(
                        id: 5, accountId: 1, name: "Lists", enabled: true, mode: .all, position: 1, conditions: [], actions: []),
                    before: []))
        case .template:
            service.templateStore.fail(with: failure)
            return .templateRemoved(TemplateInfo(id: 5, name: "Thanks", subject: "", markdown: "", files: []))
        case .savedSearch:
            service.savedSearchStore.fail(with: failure)
            return .savedSearchRemoved(SavedSearchInfo(id: 5, name: "Anna", query: "anna", sort: .newestFirst, position: 1))
        case .snooze:
            service.snoozeError = failure
            return .snooze(threadIDs: [7])
        case .unsnooze:
            service.snoozeError = failure
            return .unsnooze([SnoozeRecord(threadID: 7, until: 1_900_000_000)])
        case .folderCreated:
            // The folder on screen: the Undo is waited for.
            return .folderCreated(accountID: 2, mailboxID: 10, name: "Trips", isLabel: false)
        }
    }

    /// Delete right after the Undo, from the bar and from the key, takes nothing.
    func testWhatWasGivenAfterItIsDropped() async throws {
        for refused in Refused.allCases {
            for isFromBar in [true, false] {
                let name: String = "\(refused.rawValue), \(isFromBar ? "bar" : "key")"
                // No theme can be written there.
                let (service, model) = await CommandOrderFixtures.makeApp(themes: URL(fileURLWithPath: "/dev/null/themes"))
                if let kind = try await prepare(refused, service, model) {
                    model.undo.present(UndoOffer(kind: kind, label: "Done", accountID: 1), lifetime: .seconds(60))
                }
                let tasks: [Task<Void, Never>] = [
                    isFromBar ? model.startUndoFromBar() : model.start(.undo), model.start(.trash),
                ]
                for task in tasks {
                    await task.value
                }
                XCTAssertEqual(service.ids(in: 10), [7, 8, 9], name)
                XCTAssertEqual(model.reader.state.row?.id, 7, name)
                XCTAssertTrue(
                    model.notice != nil || model.errorToast != nil || model.undo.offer?.label.hasPrefix("Undo failed") == true,
                    "why: \(name)")
                XCTAssertNil(model.commandOrder.running, name)
                // The next one, given when that is known, is done.
                await model.start(.trash).value
                XCTAssertEqual(service.ids(in: 10), [8, 9], name)
            }
        }
    }

    /// Part of a conversation comes back: its row is opened, the notice that
    /// the rest did not stays, and Delete given meanwhile leaves it alone.
    func testPartOfAConversationComesBack() async throws {
        let (service, model) = await CommandOrderFixtures.makeApp()
        service.setThread([7, 8], threadId: 7)
        await model.refreshLive()
        await model.open(try XCTUnwrap(model.list.rows.first { $0.threadId == 7 }).id)
        await model.start(.archive).value
        guard case .move(.group(let ids), _) = model.undo.offer?.kind else {
            return XCTFail("no offer")
        }
        XCTAssertEqual(ids.count, 2)
        service.forgetUndo(of: try XCTUnwrap(ids.first))
        let before: Set<UInt64> = Set(service.ids(in: 10))
        let tasks: [Task<Void, Never>] = [model.startUndoFromBar(), model.start(.trash)]
        for task in tasks {
            await task.value
        }
        XCTAssertEqual(service.ids(in: 10).count, before.count + 1)
        XCTAssertEqual(model.notice, AppModel.tooLateToUndo)
        XCTAssertEqual(service.ids(in: 12), [31, 32])
    }
}
