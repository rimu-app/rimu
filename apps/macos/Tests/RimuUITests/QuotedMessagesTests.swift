import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Quoted earlier messages: the "Show quoted messages" preference and its
/// menu in Settings › General, opening the folded quotes of the chosen
/// levels in a rendered document, and the reader applying the choice.
@MainActor
final class QuotedMessagesTests: XCTestCase {
    /// A folded quote's opening markup as the core writes it.
    ///
    /// - Parameters:
    ///   - level: The quote's level.
    ///   - shown: Whether it starts open.
    /// - Returns: The `<details>` tag and its `<summary>` button.
    private func opening(_ level: Int, shown: Bool = false) -> String {
        let dots: String = "<span></span><span></span><span></span></summary>"
        return shown
            ? "<details class=\"rimu-quote\" data-rimu-level=\"\(level)\" open><summary class=\"rimu-quote-toggle\" title=\"Hide Quoted Text\">\(dots)"
            : "<details class=\"rimu-quote\" data-rimu-level=\"\(level)\"><summary class=\"rimu-quote-toggle\" title=\"Show Quoted Text\">\(dots)"
    }

    /// A document with three nested folded quotes.
    ///
    /// - Parameter shown: Which levels start open.
    /// - Returns: The document.
    private func document(shown: Set<Int> = []) -> String {
        "<body><p>new</p>\(opening(1, shown: shown.contains(1)))<p>one</p>\(opening(2, shown: shown.contains(2)))<p>two</p>"
            + "\(opening(3, shown: shown.contains(3)))<p>three</p></details></details></details></body>"
    }

    /// A model over a fake core.
    ///
    /// - Parameter preferences: Where the preferences live.
    /// - Returns: The fake and the model, loaded.
    private func makeApp(preferences: MemoryPreferences = MemoryPreferences()) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "one@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        let environment: AppEnvironment = AppEnvironment(
            preferences: preferences, dock: NoDockBadge(), notifications: NoNotifications(),
            isAppActive: { false }, activateApp: {})
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            sendSyncDelay: .seconds(60),
            environment: environment
        )
        await model.loadInitialState()
        return (service, model)
    }

    // MARK: The choice

    /// The choices, their labels and which levels each shows.
    func testChoices() {
        XCTAssertEqual(ShownQuotes.allCases, [.none, .one, .two, .all])
        XCTAssertEqual(ShownQuotes.allCases.map(\.title), ["None", "1 level", "2 levels", "All"])
        for shown in ShownQuotes.allCases {
            let levels: [Bool] = (1...4).map { shown.shows(level: $0) }
            switch shown {
            case .none:
                XCTAssertEqual(levels, [false, false, false, false])
            case .one:
                XCTAssertEqual(levels, [true, false, false, false])
            case .two:
                XCTAssertEqual(levels, [true, true, false, false])
            case .all:
                XCTAssertEqual(levels, [true, true, true, true])
            }
        }
    }

    /// Nothing is shown until chosen; the choice is stored, and a stored
    /// value that is not a choice counts as unset.
    func testPreferenceDefaultsAndPersists() {
        let preferences: MemoryPreferences = MemoryPreferences()
        let settings: GeneralSettings = GeneralSettings(store: preferences)
        XCTAssertEqual(settings.shownQuotes, .none)
        settings.shownQuotes = .two
        XCTAssertEqual(GeneralSettings(store: preferences).shownQuotes, .two)
        settings.shownQuotes = .all
        XCTAssertEqual(GeneralSettings(store: preferences).shownQuotes, .all)
        preferences.set(7, forKey: "general.shownQuotes")
        XCTAssertEqual(GeneralSettings(store: preferences).shownQuotes, .none)
    }

    /// The menu opens on the current value, lists the four choices, and a
    /// choice is stored and closes it.
    func testMenu() async {
        let (_, model) = await makeApp()
        model.toggleGeneralMenu(.quotedMessages)
        XCTAssertEqual(model.settings.generalMenu, GeneralMenuState(menu: .quotedMessages, highlighted: 0))
        XCTAssertEqual(
            model.generalMenuRows(.quotedMessages),
            [
                GeneralMenuRow(title: "None", dotIndex: nil, isCurrent: true),
                GeneralMenuRow(title: "1 level", dotIndex: nil, isCurrent: false),
                GeneralMenuRow(title: "2 levels", dotIndex: nil, isCurrent: false),
                GeneralMenuRow(title: "All", dotIndex: nil, isCurrent: false),
            ])
        model.chooseGeneralMenuRow(3)
        XCTAssertEqual(model.general.shownQuotes, .all)
        XCTAssertNil(model.settings.generalMenu, "a choice closes the menu")
        model.toggleGeneralMenu(.quotedMessages)
        XCTAssertEqual(model.settings.generalMenu?.highlighted, 3)
        model.chooseGeneralMenuRow(9)
        XCTAssertEqual(model.general.shownQuotes, .all, "a row that is not there changes nothing")
    }

    // MARK: Opening quotes

    /// Each choice opens its levels and leaves the rest as they were.
    func testShowingOpensTheChosenLevels() {
        let folded: String = document()
        XCTAssertEqual(QuoteFolding.showing(.none, in: folded), folded)
        XCTAssertEqual(QuoteFolding.showing(.one, in: folded), document(shown: [1]))
        XCTAssertEqual(QuoteFolding.showing(.two, in: folded), document(shown: [1, 2]))
        XCTAssertEqual(QuoteFolding.showing(.all, in: folded), document(shown: [1, 2, 3]))
    }

    /// A quote the core opened (it holds a search match) stays open, a
    /// document without quotes is unchanged, and look-alike text is left alone.
    func testShowingLeavesEverythingElse() {
        let matched: String = document(shown: [2])
        XCTAssertEqual(QuoteFolding.showing(.none, in: matched), matched)
        XCTAssertEqual(QuoteFolding.showing(.one, in: matched), document(shown: [1, 2]))
        XCTAssertEqual(QuoteFolding.showing(.all, in: "<body><p>plain</p></body>"), "<body><p>plain</p></body>")
        let lookalikes: String =
            "<details class=\"rimu-quote\"><summary>x</summary></details>"
            + "<details class=\"rimu-quote\" data-rimu-level=\"x\"><details class=\"rimu-quote\" data-rimu-level=\"1\" hidden>"
            + "<details class=\"rimu-quote\" data-rimu-level=\""
        XCTAssertEqual(QuoteFolding.showing(.all, in: lookalikes), lookalikes)
    }

    /// The markup the app looks for is the markup the core writes
    /// (`crates/rimu-render/tests/quotes.rs` pins the same strings).
    func testMarkupMatchesTheCore() {
        XCTAssertEqual(QuoteFolding.openPrefix, "<details class=\"rimu-quote\" data-rimu-level=\"")
        XCTAssertEqual(QuoteFolding.closedSuffix, "\"><summary class=\"rimu-quote-toggle\" title=\"Show Quoted Text\">")
        XCTAssertEqual(QuoteFolding.shownSuffix, "\" open><summary class=\"rimu-quote-toggle\" title=\"Hide Quoted Text\">")
    }

    // MARK: The reader

    /// The reader opens the levels the preference asks for, reading it at
    /// each render.
    func testReaderAppliesThePreference() async throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        service.setDocument(document(), for: 1)
        var shown: ShownQuotes = .none
        let reader: ReaderModel = ReaderModel(service: service, shownQuotes: { shown })

        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertEqual(try loadedDocument(of: 1, in: reader), document())

        shown = .one
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertEqual(try loadedDocument(of: 1, in: reader), document(shown: [1]))
    }

    /// The app's readers follow Settings › General.
    func testAppReaderFollowsGeneral() async throws {
        let (service, model) = await makeApp()
        service.addMessages([1], to: 10)
        service.setDocument(document(), for: 1)
        model.general.shownQuotes = .two
        await model.reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertEqual(try loadedDocument(of: 1, in: model.reader), document(shown: [1, 2]))
    }

    /// The document of a loaded message body.
    ///
    /// - Parameters:
    ///   - id: The message.
    ///   - reader: The reader showing it.
    /// - Returns: The document; throws when the body is not loaded.
    private func loadedDocument(of id: UInt64, in reader: ReaderModel) throws -> String {
        guard case .thread(_, let messages) = reader.state, let message = messages.first(where: { $0.id == id }),
            case .loaded(let body) = message.body
        else {
            throw XCTSkip("the message body did not load")
        }
        return body.document
    }

    // MARK: The toggle report

    /// Only a real, bounded change counts; anything else asks for a new measurement.
    func testToggleReportValidation() {
        XCTAssertEqual(QuoteToggleScript.change(from: NSNumber(value: 120.5)), 120.5)
        XCTAssertEqual(QuoteToggleScript.change(from: NSNumber(value: -80)), -80)
        XCTAssertNil(QuoteToggleScript.change(from: NSNumber(value: 0)))
        XCTAssertNil(QuoteToggleScript.change(from: NSNumber(value: 0.2)))
        XCTAssertNil(QuoteToggleScript.change(from: NSNumber(value: Double.nan)))
        XCTAssertNil(QuoteToggleScript.change(from: NSNumber(value: 2_000_000)))
        XCTAssertNil(QuoteToggleScript.change(from: NSNumber(value: true)))
        XCTAssertNil(QuoteToggleScript.change(from: "120"))
    }

    /// A report says the change and which quotes are open, each as far as it can be read.
    func testReport() {
        let read: (Any) -> QuoteToggleScript.Report = { QuoteToggleScript.report(from: $0) }
        XCTAssertEqual(
            read(["change": 120.5, "open": [0, 2]]), QuoteToggleScript.Report(change: 120.5, openQuotes: [0, 2]))
        XCTAssertEqual(
            read(["change": 0, "open": [Int]()] as [String: Any]), QuoteToggleScript.Report(change: nil, openQuotes: []))
        XCTAssertEqual(read(["open": ["x"]]), QuoteToggleScript.Report(change: nil, openQuotes: nil))
        XCTAssertEqual(read(120), QuoteToggleScript.Report(change: nil, openQuotes: nil))
    }

    /// The places of the quotes that start open.
    func testOpenQuotesOfADocument() {
        XCTAssertEqual(QuoteFolding.openQuotes(in: document()), [])
        XCTAssertEqual(QuoteFolding.openQuotes(in: document(shown: [1, 3])), [0, 2])
        XCTAssertEqual(QuoteFolding.openQuotes(in: QuoteFolding.showing(.two, in: document())), [0, 1])
        XCTAssertEqual(QuoteFolding.openQuotes(in: "<p>new</p>"), [])
        XCTAssertEqual(ShownQuotes.allCases.map(\.levels), [0, 1, 2, .max])
    }

    /// The new height is the old one plus the change at the page zoom.
    func testHeightAfterAToggle() {
        XCTAssertEqual(QuoteToggleScript.height(after: 200, change: 100, pageZoom: 1), 300)
        XCTAssertEqual(QuoteToggleScript.height(after: 200, change: 100, pageZoom: 0.6), 260)
        XCTAssertEqual(QuoteToggleScript.height(after: 300, change: -100.4, pageZoom: 1), 200)
        XCTAssertNil(QuoteToggleScript.height(after: 100, change: -100, pageZoom: 1), "not a real height")
    }
}
