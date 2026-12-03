import XCTest

@testable import KitteUI

/// Settings › Remote content › "ALWAYS LOAD FOR": the senders' A to Z order,
/// the "Filter senders" field's rules (Figma 236:31912, 236:32029, 236:32104,
/// 121:9449) and how the pane's model keeps them.
@MainActor
final class SenderFilterTests: XCTestCase {
    /// The Figma sample senders, out of order and in mixed case.
    private let sample: [String] = [
        "updates@bank.example", "noreply@wise.example", "Approvals@docs.example",
        "receipts@fastmail.example", "noreply@github.example", "no-reply@airline.example",
        "notifications@figma.example", "hello@northside.example", "NoReply@linear.example",
        "news@thisweekinrust.example",
    ]

    /// A to Z by the whole address, ignoring case.
    func testSortsByWholeAddressIgnoringCase() {
        XCTAssertEqual(SenderFilter.sorted(sample), [
            "Approvals@docs.example", "hello@northside.example", "news@thisweekinrust.example",
            "no-reply@airline.example", "noreply@github.example", "NoReply@linear.example",
            "noreply@wise.example", "notifications@figma.example", "receipts@fastmail.example",
            "updates@bank.example",
        ])
        XCTAssertEqual(SenderFilter.sorted(["b@x.example", "B@a.example", "a@z.example"]),
                       ["a@z.example", "B@a.example", "b@x.example"])
    }

    /// An empty filter keeps every sender, sorted.
    func testEmptyFilterKeepsEverySender() {
        XCTAssertEqual(SenderFilter.matches(sample, query: ""), SenderFilter.sorted(sample))
    }

    /// A case-insensitive substring anywhere in the address, in A to Z order.
    func testFiltersBySubstringIgnoringCase() {
        XCTAssertEqual(SenderFilter.matches(sample, query: "noreply"),
                       ["noreply@github.example", "NoReply@linear.example", "noreply@wise.example"])
        XCTAssertEqual(SenderFilter.matches(sample, query: "FIGMA.ex"), ["notifications@figma.example"])
        XCTAssertEqual(SenderFilter.matches(sample, query: "@bank"), ["updates@bank.example"])
        XCTAssertEqual(SenderFilter.matches(sample, query: "stripe"), [])
    }

    /// The field shows with more than 8 senders, and stays while it has text.
    func testFieldShowsAboveEightOrWhileTyped() {
        XCTAssertFalse(SenderFilter.showsField(senderCount: 0, query: ""))
        XCTAssertFalse(SenderFilter.showsField(senderCount: 8, query: ""))
        XCTAssertTrue(SenderFilter.showsField(senderCount: 9, query: ""))
        XCTAssertTrue(SenderFilter.showsField(senderCount: 8, query: "a"))
        XCTAssertTrue(SenderFilter.showsField(senderCount: 0, query: "a"))
    }

    /// Esc clears typed text; with nothing typed it leaves the field.
    func testEscapeClearsThenLeaves() {
        XCTAssertEqual(SenderFilter.escape(query: "noreply"), .clearText)
        XCTAssertEqual(SenderFilter.escape(query: ""), .leaveField)
    }

    /// The model sorts what the core gives, filters as the text changes, and
    /// forgets the text when the pane closes.
    func testModelSortsFiltersAndForgets() async throws {
        let service: FakeMailService = FakeMailService()
        for address in sample {
            try service.setRemoteSender(address: address, always: true)
        }
        let senders: RemoteSendersModel = RemoteSendersModel(service: service)
        await senders.load()
        XCTAssertEqual(senders.addresses, SenderFilter.sorted(sample))
        XCTAssertEqual(senders.visibleAddresses, senders.addresses)
        XCTAssertTrue(senders.showsFilterField)

        senders.filterText = "noreply"
        XCTAssertEqual(senders.visibleAddresses,
                       ["noreply@github.example", "NoReply@linear.example", "noreply@wise.example"])

        senders.paneClosed()
        XCTAssertEqual(senders.filterText, "")
        XCTAssertEqual(senders.visibleAddresses, senders.addresses)
    }

    /// Removing a sender keeps the filter and the usual undo toast; the field
    /// stays while it has text after the list drops to 8, and goes once cleared.
    func testRemovalKeepsFilterAndUndo() async throws {
        let service: FakeMailService = FakeMailService()
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        let nine: [String] = Array(SenderFilter.sorted(sample).prefix(9))
        for address in nine {
            try service.setRemoteSender(address: address, always: true)
        }
        await model.remoteSenders.load()
        model.remoteSenders.filterText = "noreply"

        await model.removeRemoteSender("noreply@github.example")

        XCTAssertEqual(model.remoteSenders.filterText, "noreply")
        XCTAssertEqual(model.remoteSenders.visibleAddresses, ["NoReply@linear.example", "noreply@wise.example"])
        XCTAssertEqual(model.remoteSenders.addresses.count, 8)
        XCTAssertTrue(model.remoteSenders.showsFilterField, "the field stays while it has text")
        XCTAssertEqual(model.undo.offer?.kind, .remoteSender(address: "noreply@github.example"))
        XCTAssertEqual(model.undo.offer?.label, "Removed noreply@github.example")

        model.remoteSenders.filterText = ""
        XCTAssertFalse(model.remoteSenders.showsFilterField)
    }
}
