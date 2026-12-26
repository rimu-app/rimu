import AppKit
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// Undo of a removed rule in Settings › Rules: it is back at its place, or not at all.
@MainActor
final class RuleRestoreTests: XCTestCase {
    /// Undo cannot bring the rule back: nothing of it is left, and the next Undo brings it back once.
    func testARefusedUndoCanBeTriedAgain() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        await model.removeRule(1)
        service.ruleStore.failReorder(with: RuleOrderFixtures.Refused())
        service.ruleStore.failSave(with: RuleOrderFixtures.Refused())
        await model.undoFromBar()
        XCTAssertEqual(RuleOrderFixtures.stored(service), "BCD")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "BCD")
        XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
        service.ruleStore.failReorder(with: nil)
        service.ruleStore.failSave(with: nil)
        await model.startUndo().value
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "ABCD")
        XCTAssertNil(model.errorToast)
        await model.startUndo().value
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD", "once")
    }

    /// Only the order cannot be stored: that does not leave the rule at the end.
    func testUndoWhileOrdersAreRefused() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        await model.removeRule(1)
        service.ruleStore.failReorder(with: RuleOrderFixtures.Refused())
        await model.undoFromBar()
        service.ruleStore.failReorder(with: nil)
        await model.startUndo().value
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "ABCD")
    }

    /// A rule that cannot be saved any more, as its folder is gone, is not tried again.
    func testARuleThatCannotBeSavedIsNotTriedAgain() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        await model.removeRule(1)
        service.ruleStore.failSave(with: RuleError.Invalid(problem: .noMailbox(index: 0), message: "no folder"))
        await model.undoFromBar()
        XCTAssertEqual(model.notice?.hasPrefix("Could not bring the rule back"), true)
        XCTAssertNil(model.undo.newest)
    }

    /// The list cannot be read: the rule is back, so it is shown and nothing is said.
    func testTheRuleIsShownWithoutReading() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        await model.removeRule(2)
        service.failReads(of: ["rules"], with: RuleOrderFixtures.Refused())
        await model.undoFromBar()
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "ABCD")
        XCTAssertNil(model.notice)
    }

    /// Two neighbours come back, the last removed first, each to its place.
    func testTwoRemovedRules() async throws {
        for ids in [[1, 2], [2, 1]] as [[Int64]] {
            let (service, model) = try await RuleOrderFixtures.makeApp()
            await model.removeRule(ids[0])
            await model.removeRule(ids[1])
            await model.startUndo().value
            await model.startUndo().value
            XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD", "removed: \(ids)")
        }
    }

    /// Undo given while a move waits comes after it and keeps it, and so does
    /// a move given after the Undo.
    func testUndoWhileAMoveWaits() async throws {
        for movesAgain in [false, true] {
            let (service, model) = try await RuleOrderFixtures.makeApp()
            await model.removeRule(1)
            let hold: HeldCall = RuleOrderFixtures.holdOrders(service, ofAccount: 1)
            var tasks: [Task<Void, Never>] = [model.startMovingRule(3, by: .up)]
            try await QuickReplyFixtures.waitUntil { hold.isWaiting }
            tasks.append(model.startUndoFromBar())
            // The Undo has begun when the move goes on.
            try await Task.sleep(for: .milliseconds(100))
            if movesAgain {
                tasks.append(model.startMovingRule(3, by: .down))
            }
            hold.release()
            for task in tasks {
                await task.value
            }
            let expected: String = movesAgain ? "ABCD" : "ACBD"
            XCTAssertEqual(RuleOrderFixtures.stored(service), expected)
            XCTAssertEqual(RuleOrderFixtures.shown(model), expected)
            XCTAssertNil(model.errorToast)
        }
    }

    /// The move Undo waited for is refused: it is taken back, the rule is
    /// back at its place, and Retry keeps it there.
    func testUndoAfterARefusedMove() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        await model.removeRule(1)
        let hold: HeldCall = RuleOrderFixtures.holdOrders(service, ofAccount: 1)
        service.ruleStore.failReorder(with: RuleOrderFixtures.Refused())
        let move: Task<Void, Never> = model.startMovingRule(3, by: .up)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        let undo: Task<Void, Never> = model.startUndoFromBar()
        try await Task.sleep(for: .milliseconds(100))
        hold.release()
        await move.value
        await undo.value
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "ABCD")
        XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
        service.ruleStore.failReorder(with: nil)
        await model.errorRetry?()
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ACBD")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "ACBD")
    }

    /// Neither the Undo nor the move given after it can be saved: the list
    /// goes back to what the store has.
    func testAMoveAfterARefusedUndo() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        await model.removeRule(1)
        service.ruleStore.failSave(with: RuleOrderFixtures.Refused())
        service.ruleStore.failReorder(with: RuleOrderFixtures.Refused())
        service.failReads(of: ["rules"], with: RuleOrderFixtures.Refused())
        let offer: UndoOffer = try XCTUnwrap(model.undo.offer)
        guard case .ruleRemoved(let removed) = offer.kind else {
            return XCTFail("no removal to undo")
        }
        let undo: Task<UndoOutcome, Never> = Task { await model.restoreRule(removed, of: offer) }
        await Task.yield()
        XCTAssertEqual(model.rules.orders[1]?.waiting, 1)
        await model.startMovingRule(3, by: .up).value
        let outcome: UndoOutcome = await undo.value
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(RuleOrderFixtures.shown(model), "BCD")
        XCTAssertEqual(RuleOrderFixtures.stored(service), "BCD")
    }

    /// The row shows an older version: Undo brings back what was stored when
    /// the rule was removed, at the place it had there.
    func testUndoBringsBackWhatWasStored() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        var newer: RuleDraftInfo = RuleOrderFixtures.draft("N", accountID: 1)
        newer.enabled = false
        newer.mode = .any
        newer.actions = [RuleActionInfo(kind: .star, mailboxId: nil)]
        try service.updateRule(ruleId: 1, draft: newer)
        try service.reorderRules(accountId: 1, order: [2, 3, 1])
        let stored: RuleInfo = try XCTUnwrap(service.ruleStore.all.first { $0.id == 1 })
        await model.removeRule(1)
        XCTAssertEqual(model.undo.offer?.label, "Removed N")
        await model.undoFromBar()
        XCTAssertEqual(service.ruleStore.all.first { $0.id == 1 }, stored)
        XCTAssertEqual(RuleOrderFixtures.shown(model), "BCND")
    }

    /// A rule that was gone already leaves the list, and nothing is offered.
    func testRemovingARuleThatIsGone() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        _ = try service.removeRule(ruleId: 1)
        await model.removeRule(1)
        XCTAssertNil(model.undo.offer)
        XCTAssertEqual(RuleOrderFixtures.shown(model), "BCD")
    }

    /// The list cannot be read: the removed rule is not shown any more.
    func testARemovedRuleGoesWithoutReading() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        service.failReads(of: ["rules"], with: RuleOrderFixtures.Refused())
        await model.removeRule(1)
        XCTAssertEqual(RuleOrderFixtures.shown(model), "BCD")
    }

    /// A rule removed while a move waits comes back to the place the move gave it.
    func testRemovingWhileAMoveWaits() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        let hold: HeldCall = RuleOrderFixtures.holdOrders(service, ofAccount: 1)
        let move: Task<Void, Never> = model.startMovingRule(3, by: .up)
        try await QuickReplyFixtures.waitUntil { hold.isWaiting }
        let removal: Task<Void, Never> = Task { await model.removeRule(3) }
        try await Task.sleep(for: .milliseconds(100))
        hold.release()
        await move.value
        await removal.value
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ABD")
        await model.undoFromBar()
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ACBD")
        XCTAssertEqual(RuleOrderFixtures.shown(model), "ACBD")
    }

    /// The Undo that works takes away the notice about the one that did
    /// not, and no other.
    func testTheNoticeGoesWithTheUndoThatWorks() async throws {
        for other in [nil, "Something else"] as [String?] {
            let (service, model) = try await RuleOrderFixtures.makeApp()
            await model.removeRule(1)
            service.ruleStore.failSave(with: RuleOrderFixtures.Refused())
            await model.startUndo().value
            XCTAssertEqual(model.notice?.hasPrefix("Could not bring the rule back"), true)
            other.map { model.notice = $0 }
            service.ruleStore.failSave(with: nil)
            await model.startUndo().value
            XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD")
            XCTAssertEqual(model.notice, other)
        }
    }

    /// Undo on the bar in Settings fails there: Retry brings the rule back once.
    func testAFailedUndoOfSettingsIsShownThere() async throws {
        let (service, model) = try await RuleOrderFixtures.makeApp()
        await model.removeRule(1)
        service.ruleStore.failSave(with: RuleOrderFixtures.Refused())
        await model.undoFromBar()
        XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
        XCTAssertNil(model.notice)
        await model.retryErrorToast()
        XCTAssertEqual(model.errorToast, .mailRuleNotSaved, "still failing")
        service.ruleStore.failSave(with: nil)
        await model.retryErrorToast()
        XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD")
        XCTAssertNil(model.errorToast)
        XCTAssertNil(model.undo.newest)
    }

    /// `⌘Z` or Edit › Undo fails: Settings says so when it had the keyboard
    /// as the Undo was given, whatever has it by then, else the main window.
    func testAFailedUndoIsShownWhereItWasGiven() async throws {
        for (isInSettings, waits) in [(true, false), (true, true), (false, false), (false, true)] {
            let (service, model) = try await RuleOrderFixtures.makeApp()
            await model.removeRule(1)
            service.ruleStore.failSave(with: RuleOrderFixtures.Refused())
            let earlier: CommandTurn? = waits ? model.commandOrder.begin(.rows([])) : nil
            model.settings.isInFront = isInSettings
            let undo: Task<Void, Never> = try XCTUnwrap(model.startFromMenu(.undo))
            XCTAssertEqual(model.commandOrder.hasWaiting, waits)
            model.settings.isInFront = !isInSettings
            if let earlier {
                model.commandOrder.end(earlier, arrived: true)
            }
            await undo.value
            XCTAssertEqual(model.errorToast, isInSettings ? .mailRuleNotSaved : nil)
            XCTAssertEqual(model.notice == nil, isInSettings)
            service.ruleStore.failSave(with: nil)
            await model.startUndo().value
            XCTAssertEqual(RuleOrderFixtures.stored(service), "ABCD")
            XCTAssertNil(model.errorToast)
            XCTAssertNil(model.notice)
        }
    }

    /// The Settings window tells the model when it has the keyboard.
    func testSettingsIsInFrontWhileItHasTheKeyboard() async throws {
        let (_, model) = try await RuleOrderFixtures.makeApp()
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 100, height: 100), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: Color.clear.modifier(SettingsFrontTracker(settings: model.settings)))
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(100))
        for (name, isInFront) in [(NSWindow.didBecomeKeyNotification, true), (NSWindow.didResignKeyNotification, false)] {
            NotificationCenter.default.post(name: name, object: window)
            XCTAssertEqual(model.settings.isInFront, isInFront)
        }
    }

    /// The account of the rule goes, or the folder it files into: so does Retry.
    func testRetryGoesWithWhatTheRuleNeeds() async throws {
        let losses: [@MainActor (AppModel) async throws -> Void] = [
            { try await $0.removeAccount(1) },
            { await $0.mailboxesVanished(VanishedMailboxes(owners: [11: 1])) },
        ]
        for lose in losses {
            let (service, model) = try await RuleOrderFixtures.makeApp()
            var filing: RuleDraftInfo = RuleOrderFixtures.draft("A", accountID: 1)
            filing.actions = [RuleActionInfo(kind: .moveTo, mailboxId: 11)]
            try service.updateRule(ruleId: 1, draft: filing)
            await model.removeRule(1)
            service.ruleStore.failSave(with: RuleOrderFixtures.Refused())
            await model.undoFromBar()
            XCTAssertEqual(model.errorToast, .mailRuleNotSaved)
            try await lose(model)
            XCTAssertNil(model.errorToast)
        }
    }
}
