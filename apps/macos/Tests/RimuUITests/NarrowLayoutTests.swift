import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// Small windows and larger text: the sidebar gives way before the reading
/// pane does, and actions keep their whole titles.
@MainActor
final class NarrowLayoutTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { TextScale.shared.apply(.default) }
    }

    /// The size a view takes when it is offered a width.
    ///
    /// - Parameters:
    ///   - view: The view.
    ///   - width: The width.
    /// - Returns: The size; wider than `width` when the view does not fit.
    private func size<Content: View>(of view: Content, width: CGFloat) -> CGSize {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 10_000))
    }

    /// A window model on a fake core with nothing in it.
    private func makeModel() -> AppModel {
        AppModel(
            service: FakeMailService(),
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }))
    }

    /// Larger text asks for a wider window before the sidebar gets its
    /// column; at Default and Small it is the design's 1100.
    func testTheSidebarNeedsMoreRoomAtLargerText() {
        XCTAssertEqual(MainColumns.sidebarNeeds(textFactor: TextSize.default.scale), 1100)
        XCTAssertEqual(MainColumns.sidebarNeeds(textFactor: TextSize.small.scale), 1100)
        let columns: MainColumns = MainColumns(store: MemoryPreferences())
        columns.windowResized(to: 1100)
        XCTAssertTrue(columns.showsSidebarColumn)
        TextScale.shared.apply(.larger)
        XCTAssertFalse(columns.showsSidebarColumn, "follows the text size without a resize")
        columns.windowResized(to: 1440)
        XCTAssertTrue(columns.showsSidebarColumn)
    }

    /// A sidebar open over the list is closed, not only hidden, by a text
    /// size that gives it its column back.
    func testATextSizeThatFitsTheColumnClosesTheSidebarOverTheList() {
        let store: MemoryPreferences = MemoryPreferences()
        let columns: MainColumns = MainColumns(store: store)
        columns.windowResized(to: 1100)
        TextScale.shared.apply(.larger)
        columns.toggleSidebar()
        XCTAssertTrue(columns.showsSidebarOverList)
        TextScale.shared.apply(.default)
        XCTAssertTrue(columns.showsSidebarColumn)
        TextScale.shared.apply(.larger)
        XCTAssertFalse(columns.showsSidebarOverList)
        XCTAssertTrue(MainColumns(store: store).showsSidebar)
    }

    /// A list dragged wide gives way to the reading pane in every window
    /// and at every text size, and gets its width back with the room.
    func testTheListLeavesRoomForTheReadingPane() {
        let columns: MainColumns = MainColumns(store: MemoryPreferences())
        columns.listWidth = MainColumns.listWidths.upperBound
        columns.sidebarWidth = MainColumns.sidebarWidths.upperBound
        for size in TextSize.allCases {
            TextScale.shared.apply(size)
            for window: CGFloat in [900, 1099, 1100, 1101, 1245, 1246, 1247, 1440] {
                columns.windowResized(to: window)
                let sidebar: CGFloat = columns.showsSidebarColumn ? columns.sidebarWidth : 0
                XCTAssertGreaterThanOrEqual(
                    window - sidebar - columns.shownListWidth, Metrics.scaled(MainColumns.readerNeeds), "\(size) at \(window)")
                XCTAssertGreaterThanOrEqual(columns.shownListWidth, MainColumns.listWidths.lowerBound, "\(size) at \(window)")
            }
        }
        columns.windowResized(to: 1600)
        XCTAssertEqual(columns.shownListWidth, MainColumns.listWidths.upperBound)
    }

    /// The window counts as small by the width it has, not by the width its
    /// columns would like, which at larger text is more.
    func testTheWindowIsMeasuredNotItsContent() {
        let model: AppModel = makeModel()
        TextScale.shared.apply(.larger)
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 560), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host: NSHostingView = NSHostingView(rootView: MainWindow(model: model))
        host.sizingOptions = []
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(model.columns.isSmallWindow)
        window.contentView = nil
        window.close()
    }

    /// The Outbox strip is one line as designed, and moves its links to a
    /// second one when the text would have next to nothing.
    func testTheOutboxStripMovesItsLinksToASecondLine() {
        let strip: SendStatusStrip = SendStatusStrip(
            state: OutboxPresentation.strip(.waiting(attempts: 2)), onLink: { _ in })
        XCTAssertEqual(size(of: strip, width: 440).height, 34)
        TextScale.shared.apply(.larger)
        let narrow: CGSize = size(of: strip, width: 440)
        XCTAssertGreaterThan(narrow.height, Metrics.scaled(34) + 10)
        XCTAssertLessThanOrEqual(narrow.width, 440)
        XCTAssertEqual(size(of: strip, width: 700).height, Metrics.scaled(34))
    }

    /// The invitation's answers keep their titles: what does not fit wraps.
    func testTheInvitationsActionsWrap() {
        let card: RimuUI.InviteCard = RimuUI.InviteCard(
            title: "Review", start: .allDay(year: 2026, month: 12, day: 2), end: .allDay(year: 2026, month: 12, day: 2),
            location: nil, organizerName: "Anna", guestNames: [], youAreGuest: true, state: .unanswered)
        let view: InviteCardView = InviteCardView(
            card: card, isMenuOpen: false, onAnswer: { _ in }, onAddToCalendar: {}, onToggleMenu: {}, onCloseMenu: {})
        let designed: CGFloat = size(of: view, width: 408).height
        XCTAssertEqual(size(of: view, width: 800).height, designed)
        TextScale.shared.apply(.larger)
        let wide: CGFloat = size(of: view, width: 800).height
        XCTAssertGreaterThan(size(of: view, width: 340).height, wide + 20)
    }

    /// The reply row drops its keycaps before a title is cut: it fits a
    /// width that the keycaps would exceed.
    func testTheReplyRowDropsItsKeycaps() {
        let model: AppModel = makeModel()
        let row: QuickReplyIdleRow = QuickReplyIdleRow(model: model, reader: model.reader, draft: nil)
        TextScale.shared.apply(.larger)
        XCTAssertLessThanOrEqual(size(of: row, width: 330).width, 330)
        XCTAssertEqual(size(of: row, width: 700).width, 700)
    }

    /// A form caption is 14 high on one line, and wraps instead of being cut
    /// where the line is too short for it.
    func testAFormCaptionWraps() {
        let caption: FormCaption = FormCaption(text: "Show every email in your font and colors, without the sender's layout")
        for textSize in TextSize.allCases {
            TextScale.shared.apply(textSize)
            XCTAssertEqual(size(of: caption, width: 800).height, Metrics.scaled(14), accuracy: 1, "\(textSize)")
            XCTAssertGreaterThan(size(of: caption, width: 200).height, Metrics.scaled(14) * 1.8, "\(textSize)")
        }
    }
}
