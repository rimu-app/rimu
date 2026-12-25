import AppKit
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// One state is told once: without an account and for a search that finds
/// nothing the list speaks, and the other panes stay quiet.
@MainActor
final class EmptyStatesTests: XCTestCase {
    /// Without an account nothing but the list speaks: All inboxes is drawn
    /// selected and named in the toolbar, without counts or filter buttons.
    func testNoAccount() async {
        let model: AppModel = QuickReplyFixtures.makeUnloadedModel(FakeMailService())
        XCTAssertFalse(model.hasNoAccount, "not known before the mailboxes are read")
        XCTAssertFalse(model.keepsEmptyReaderQuiet)

        await model.loadInitialState()

        XCTAssertTrue(model.hasNoAccount)
        XCTAssertTrue(model.keepsEmptyReaderQuiet)
        XCTAssertEqual(model.toolbarTitle, "All inboxes")
        XCTAssertFalse(model.showsQuickFilterButtons)
        let kinds: [SmartMailbox] = [.allInboxes, .starred, .snoozed, .drafts, .sent, .archive, .spam, .trash]
        for kind: SmartMailbox in kinds {
            XCTAssertEqual(model.isSmartRowSelected(kind), kind == .allInboxes, "\(kind)")
            XCTAssertEqual(model.smartRowCount(SmartMailboxInfo(kind: kind, total: 3, unread: 2)), 0, "\(kind)")
        }
        await model.select(.smart(.starred))
        XCTAssertTrue(model.isSmartRowSelected(.starred))
        XCTAssertFalse(model.isSmartRowSelected(.allInboxes))
        XCTAssertFalse(model.showsQuickFilterButtons)
        XCTAssertTrue(model.keepsEmptyReaderQuiet)
    }

    /// With an account the counts, the selection and the reading pane's own text are back.
    func testWithAnAccount() async {
        let model: AppModel = QuickReplyFixtures.makeUnloadedModel(QuickReplyFixtures.makeService())
        await model.loadInitialState()
        XCTAssertFalse(model.hasNoAccount)
        XCTAssertFalse(model.keepsEmptyReaderQuiet)
        XCTAssertTrue(model.isSmartRowSelected(.allInboxes))
        XCTAssertTrue(model.showsQuickFilterButtons)
        XCTAssertEqual(model.smartRowCount(SmartMailboxInfo(kind: .allInboxes, total: 3, unread: 2)), 2)
        XCTAssertEqual(model.smartRowCount(SmartMailboxInfo(kind: .snoozed, total: 3, unread: 2)), 3)
    }

    /// "Add Account" opens the Add Account window, again when it is already open.
    func testAddAccountOpensTheWindow() async {
        let model: AppModel = QuickReplyFixtures.makeUnloadedModel(FakeMailService())
        await model.loadInitialState()
        let view: NoAccountView = NoAccountView { model.beginOnboarding() }
        view.onAdd()
        XCTAssertTrue(model.wantsOnboardingWindow)
        let onboarding: OnboardingModel? = model.onboarding
        XCTAssertEqual(onboarding?.step, .welcome)
        model.onboardingWindowOpened()
        view.onAdd()
        XCTAssertTrue(model.wantsOnboardingWindow, "brought forward")
        XCTAssertTrue(model.onboarding === onboarding)
    }

    /// A search without hits: no count beside the list's message and an
    /// empty reading pane, also after the first sync; with hits, or after a
    /// failure, both speak as before.
    func testSearchWithoutHits() async {
        let service: FakeMailService = QuickReplyFixtures.makeService()
        service.setSearchHits("invoice", [2, 3])
        let model: AppModel = QuickReplyFixtures.makeUnloadedModel(service)
        await model.loadInitialState()

        await search("nothing", in: model)
        XCTAssertEqual(model.list.searchTotal, 0)
        XCTAssertEqual(model.toolbarTitle, "Search")
        XCTAssertTrue(model.keepsEmptyReaderQuiet)
        XCTAssertFalse(model.isSmartRowSelected(.allInboxes))

        await search("invoice", in: model)
        XCTAssertEqual(model.toolbarTitle, "2 results")
        XCTAssertFalse(model.keepsEmptyReaderQuiet)

        service.failSearch(with: RimuError.Storage(message: "broken index"))
        await search("anything", in: model)
        XCTAssertNotNil(model.list.loadError)
        XCTAssertFalse(model.keepsEmptyReaderQuiet, "a failure is not an empty result")
    }

    /// The reading pane draws nothing but its background for a search
    /// without hits and without an account, and its own text otherwise.
    func testReadingPaneIsBlank() async throws {
        let empty: AppModel = QuickReplyFixtures.makeUnloadedModel(FakeMailService())
        XCTAssertGreaterThan(try coloursInReadingPane(of: empty), 1, "before the mailboxes are read")
        await empty.loadInitialState()
        XCTAssertEqual(try coloursInReadingPane(of: empty), 1, "no account")

        let model: AppModel = QuickReplyFixtures.makeUnloadedModel(QuickReplyFixtures.makeService())
        await model.loadInitialState()
        XCTAssertGreaterThan(try coloursInReadingPane(of: model), 1, "a mailbox")
        await search("nothing", in: model)
        XCTAssertEqual(try coloursInReadingPane(of: model), 1, "no results")
    }

    // MARK: Helpers

    /// Search and wait for the results.
    ///
    /// - Parameters:
    ///   - query: The query.
    ///   - model: The window model.
    private func search(_ query: String, in model: AppModel) async {
        model.updateSearch(query)
        await model.searchTask?.value
    }

    /// Draw the mailbox tab's reading pane in a window outside every display.
    ///
    /// - Parameter model: The window model.
    /// - Returns: How many different colours the picture has.
    private func coloursInReadingPane(of model: AppModel) throws -> Int {
        _ = NSApplication.shared
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 300), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view: NSHostingView = NSHostingView(rootView: ReadingPaneView(model: model, reader: model.reader))
        window.contentView = view
        window.layoutIfNeeded()
        let bitmap: NSBitmapImageRep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        var colours: Set<[Int]> = []
        for y: Int in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x: Int in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                var pixel: [Int] = [0, 0, 0, 0]
                bitmap.getPixel(&pixel, atX: x, y: y)
                colours.insert(pixel)
            }
        }
        return colours.count
    }
}
