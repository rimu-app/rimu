import AppKit
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// Where the date stands in an expanded message's sender row (Figma "67 ·
/// Date in the message header").
@MainActor
final class MessageFromRowTests: XCTestCase {
    /// The hosted row's height.
    private let height: CGFloat = 120

    override func tearDown() async throws {
        await MainActor.run { TextScale.shared.apply(.default) }
    }

    /// The accessibility elements of a hosted sender row.
    ///
    /// - Parameters:
    ///   - to: The recipients' names.
    ///   - cc: The names in copy.
    ///   - titled: Whether the window shows titles under icons.
    ///   - width: The row's width.
    /// - Returns: The elements, depth first.
    private func elements(to: [String], cc: [String] = [], titled: Bool, width: CGFloat = 700) async throws -> [NSObject] {
        let model: AppModel = AppModel(
            service: FakeMailService(),
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }))
        let people: ([String]) -> [Person] = { $0.map { Person(name: $0, email: "someone@example.com") } }
        let details: MessageDetailsInfo = MessageDetailsInfo(
            from: people(["Sender 1"]), to: people(to), cc: people(cc), subject: "Subject 1", attachments: [],
            mailboxId: 10)
        let row: some View = MessageFromRow(
            model: model, reader: model.reader, row: FakeMailService.row(id: 1, read: true), details: details,
            isSimplified: false
        )
        .frame(width: width, height: height)
        .environment(\.showsIconTitles, titled)
        return try await HostedAccessibility.open(
            NSHostingView(rootView: row), size: CGSize(width: width, height: height), in: self)
    }

    /// The frame of the element that reads as a text, on the screen (y up).
    ///
    /// - Parameters:
    ///   - text: Its label, or its value for a plain text.
    ///   - elements: The elements to look in.
    /// - Returns: The frame.
    private func frame(of text: String, in elements: [NSObject]) throws -> CGRect {
        let found: NSObject? = elements.first { $0.spokenLabel == text || $0.spokenValue as? String == text }
        let element: NSObject = try XCTUnwrap(
            found, "no \(text) in \(elements.map { $0.spokenLabel ?? $0.spokenValue as? String ?? "-" })")
        return (element as AnyObject).accessibilityFrame()
    }

    /// The date as the row writes it.
    private var date: String {
        MessageFormatting.fullDate(FakeMailService.row(id: 1, read: true).date)
    }

    /// The date starts under the sender's name, and the recipients follow on its line.
    func testTheDateIsUnderTheSenderBeforeTheRecipients() async throws {
        let elements: [NSObject] = try await elements(to: ["Anna"], titled: true)
        let sender: CGRect = try frame(of: "Sender 1", in: elements)
        let date: CGRect = try frame(of: date, in: elements)
        let anna: CGRect = try frame(of: "Anna", in: elements)
        XCTAssertEqual(date.minX, sender.minX, accuracy: 1)
        XCTAssertLessThan(date.midY, sender.minY)
        XCTAssertGreaterThan(anna.minX, date.maxX)
        XCTAssertEqual(anna.midY, date.midY, accuracy: 0.6)
    }

    /// The buttons' titles are on the date's line at every text size, with and without a cc line.
    func testTheTitlesAreOnTheDatesLine() async throws {
        for textSize in TextSize.allCases {
            TextScale.shared.apply(textSize)
            for cc in [[], ["Bob"]] {
                let elements: [NSObject] = try await elements(to: ["Anna"], cc: cc, titled: true)
                let date: CGRect = try frame(of: date, in: elements)
                let button: CGRect = try frame(of: "Simplify", in: elements)
                // The title is the button's lowest 12 pt line, 3 above its edge.
                let titleMiddle: CGFloat = button.minY + 3 + Metrics.scaled(12) / 2
                XCTAssertEqual(titleMiddle, date.midY, accuracy: 1, "\(textSize), cc: \(cc)")
            }
        }
    }

    /// Buttons without titles are centred on the sender's and the date's lines, also over a cc line.
    func testIconsAreCentredOnTheTwoLines() async throws {
        for cc in [[], ["Bob"]] {
            let elements: [NSObject] = try await elements(to: ["Anna"], cc: cc, titled: false)
            let sender: CGRect = try frame(of: "Sender 1", in: elements)
            let date: CGRect = try frame(of: date, in: elements)
            let button: CGRect = try frame(of: "Simplify", in: elements)
            XCTAssertEqual(button.midY, (sender.maxY + date.minY) / 2, accuracy: 1, "cc: \(cc)")
        }
    }

    /// In a narrow row a long list of recipients is cut, not the date or the count after the names.
    func testALongListGivesWayToTheDate() async throws {
        let names: [String] = ["Alexandra Morgan-Whitfield", "Bartholomew Ruiz", "Ines Castro", "Priya Nair", "Owen Hart"]
        let wide: [NSObject] = try await elements(to: names, titled: true, width: 1200)
        let narrow: [NSObject] = try await elements(to: names, titled: true, width: 460)
        for text in [date, "+2"] {
            XCTAssertEqual(try frame(of: text, in: narrow).width, try frame(of: text, in: wide).width, accuracy: 0.6, text)
        }
        XCTAssertLessThanOrEqual(try frame(of: "+2", in: narrow).maxX, try frame(of: "Simplify", in: narrow).minX)
    }

    /// Without recipients the line is the date alone, with no "·" after it.
    func testWithoutRecipientsTheDateIsAlone() async throws {
        let elements: [NSObject] = try await elements(to: [], titled: true)
        _ = try frame(of: date, in: elements)
        XCTAssertFalse(elements.contains { $0.spokenLabel == "to" || $0.spokenValue as? String == "to" })
    }
}
