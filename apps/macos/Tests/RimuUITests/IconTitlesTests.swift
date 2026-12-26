import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// Titles under icons: which buttons get one, when a window has room for
/// them, and where the toolbar's parts stand (Figma "62 · Titles under icons").
@MainActor
final class IconTitlesTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { TextScale.shared.apply(.default) }
    }

    /// The size a view takes.
    ///
    /// - Parameters:
    ///   - view: The view.
    ///   - titled: Whether the window shows titles.
    /// - Returns: Its size.
    private func size<Content: View>(of view: Content, titled: Bool) -> CGSize {
        NSHostingController(rootView: view.fixedSize().environment(\.showsIconTitles, titled))
            .sizeThatFits(in: CGSize(width: 2000, height: 2000))
    }

    /// A window model on a fake core with nothing in it.
    private func makeModel() -> AppModel {
        AppModel(
            service: FakeMailService(),
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }))
    }

    /// A button shows its caption only where the window shows titles, and
    /// one without a caption never changes.
    func testOnlyACaptionedButtonGrows() {
        let captioned: IconButton = IconButton(icon: .star, title: "Star", caption: "Star") {}
        XCTAssertEqual(size(of: captioned, titled: false), CGSize(width: 28, height: 28))
        XCTAssertEqual(size(of: captioned, titled: true), CGSize(width: 40, height: 35))
        let plain: IconButton = IconButton(icon: .star, title: "Star") {}
        XCTAssertEqual(size(of: plain, titled: true), CGSize(width: 28, height: 28))
    }

    /// The three filters are equally wide at every text size, as the toolbar counts on.
    func testTheFiltersAreEquallyWide() {
        let model: AppModel = makeModel()
        for textSize in TextSize.allCases {
            TextScale.shared.apply(textSize)
            for titled in [false, true] {
                XCTAssertEqual(
                    size(of: QuickFilterButtons(model: model), titled: titled).width,
                    QuickFilterButtons.width(titled: titled), accuracy: 0.6, "\(textSize), titled: \(titled)")
            }
        }
    }

    /// The design's narrowest window with titles is 1,280 wide; a narrower
    /// one, or one whose list was dragged wide, has icons only.
    func testTitlesNeedARoomyReadingPane() {
        let columns: MainColumns = MainColumns(store: MemoryPreferences())
        columns.windowResized(to: 1280)
        XCTAssertTrue(columns.fitsIconTitles)
        columns.windowResized(to: 1260)
        XCTAssertFalse(columns.fitsIconTitles)
        columns.windowResized(to: 1440)
        columns.listWidth = MainColumns.listWidths.upperBound
        XCTAssertFalse(columns.fitsIconTitles)
        columns.windowResized(to: 1500)
        XCTAssertTrue(columns.fitsIconTitles)
        TextScale.shared.apply(.larger)
        XCTAssertFalse(columns.fitsIconTitles, "larger titles need more room")
    }

    /// A window too small for the sidebar's column keeps its icons, also
    /// where its pane alone would be wide enough.
    func testASmallWindowHasNoTitles() {
        let columns: MainColumns = MainColumns(store: MemoryPreferences())
        columns.windowResized(to: 1099)
        XCTAssertGreaterThan(1099 - columns.shownListWidth, IconTitles.paneNeeds)
        XCTAssertFalse(columns.fitsIconTitles)
        columns.showsSidebar = false
        columns.windowResized(to: 1100)
        XCTAssertTrue(columns.fitsIconTitles)
    }

    /// The search field starts where the message does: 420 into the toolbar
    /// at the design's list width, with or without the sidebar.
    func testTheSearchFieldStartsWhereTheMessageDoes() {
        for leading: CGFloat in [16, 80] {
            let width: CGFloat = MainToolbarLayout.listSideWidth(
                listWidth: 380, leadingPadding: leading, filtersWidth: QuickFilterButtons.width(titled: true))
            XCTAssertEqual(leading + width + MainToolbarLayout.gap, 420)
        }
        let narrow: CGFloat = MainToolbarLayout.listSideWidth(listWidth: 280, leadingPadding: 80, filtersWidth: 136)
        XCTAssertEqual(narrow, 120 + 136 + 32, "the title keeps its room")
    }

    /// Where the search field's text stands in the main window.
    ///
    /// - Parameter width: The window's width.
    /// - Returns: The text field's frame in the window.
    private func searchTextFrame(windowWidth width: CGFloat) throws -> CGRect {
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 700), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.contentView = nil
            window.close()
        }
        let host: NSHostingView = NSHostingView(rootView: MainWindow(model: makeModel()))
        host.sizingOptions = []
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        var views: [NSView] = [host]
        while let view = views.popLast() {
            if let field = view as? NSTextField, field.isEditable {
                return field.convert(field.bounds, to: nil)
            }
            views += view.subviews
        }
        throw XCTSkip("The search field is not drawn by an NSTextField")
    }

    /// In the window, the field's text is 34 inside a field that starts
    /// where the message does; in a small window the field takes the room
    /// between the two sides, up to its widest size.
    func testTheSearchFieldInTheWindow() throws {
        for width: CGFloat in [1280, 1440] {
            XCTAssertEqual(try searchTextFrame(windowWidth: width).minX, 232 + 420 + 34, accuracy: 3, "\(width)")
        }
        XCTAssertGreaterThan(try searchTextFrame(windowWidth: 1050).width, 420)
    }

    /// The pinned header takes over where its own buttons lie, titled or not.
    func testThePinnedHeaderTakesOverAtItsButtons() {
        XCTAssertEqual(PinnedHeader.headerTop(titled: false), 12)
        XCTAssertEqual(PinnedHeader.headerTop(titled: true), 8.5)
        XCTAssertEqual(IconTitles.height, 35)
    }

    /// Spam's short title follows its action.
    func testSpamCaptions() {
        XCTAssertEqual(SpamAction.moveToSpam.caption, "Spam")
        XCTAssertEqual(SpamAction.notSpam.caption, "Not Spam")
    }

    /// The tooltip delay is a default of this app: a stored choice wins and nothing is written.
    func testTheTooltipDelayIsOnlyADefault() throws {
        let name: String = "IconTitlesTests.\(UUID().uuidString)"
        let defaults: UserDefaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        TooltipDelay.register(in: defaults)
        XCTAssertEqual(defaults.integer(forKey: TooltipDelay.key), 200)
        XCTAssertNil(defaults.persistentDomain(forName: name)?[TooltipDelay.key])
        defaults.set(900, forKey: TooltipDelay.key)
        XCTAssertEqual(defaults.integer(forKey: TooltipDelay.key), 900)
    }
}
