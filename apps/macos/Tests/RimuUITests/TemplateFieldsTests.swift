import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A template's fill-in fields: reading them in a text, filling them, and
/// the texts built from templates.
@MainActor
final class TemplateFieldsTests: XCTestCase {
    /// Fields are found whatever their case and inner spacing; other braces are plain text.
    func testFieldsAreFoundIgnoringCaseAndSpacing() {
        let text: String = "Hi {First Name}, {  first   name }, {firstname}, {anything}, {my full name} {date"
        XCTAssertEqual(TemplateFields.matches(in: text).map(\.field), [.firstName, .firstName, .myFullName])
        XCTAssertEqual(TemplateFields.firstWritten(in: text), "{First Name}")
        XCTAssertNil(TemplateFields.firstWritten(in: "Use {braces} and {name} freely."))
    }

    /// Every field has a name the reader finds again.
    func testEveryFieldIsFoundByItsToken() {
        for field in TemplateField.allCases {
            XCTAssertEqual(TemplateFields.matches(in: "a \(field.token) b").map(\.field), [field])
            XCTAssertEqual(TemplateField.named(field.rawValue.uppercased()), field)
            XCTAssertFalse(field.menuTitle.isEmpty)
        }
    }

    /// The ranges to colour are those of the fields, in UTF-16 units.
    func testRangesCoverTheFields() {
        let text: String = "Привет {first name}! 👋 {date}"
        let ranges: [NSRange] = TemplateFields.ranges(in: text)
        XCTAssertEqual(ranges.map { (text as NSString).substring(with: $0) }, ["{first name}", "{date}"])
    }

    /// Known values replace their fields; a field without a value, or with an empty one, stays as written.
    func testFillLeavesUnknownFieldsAsWritten() {
        let values: TemplateFieldValues = TemplateFieldValues([.firstName: "Anna", .fullName: "", .date: "15 December 2026"])
        XCTAssertEqual(
            TemplateFields.fill("Hi {First name}, {full name} <{email address}> on {date}. {other}", with: values),
            "Hi Anna, {full name} <{email address}> on 15 December 2026. {other}")
        XCTAssertEqual(
            TemplateFields.unfilled(in: "{first name} {full name} {email address} {full name}", with: values),
            [.fullName, .emailAddress])
    }

    /// The date is the long date of the Mac's region.
    func testDateIsTheLongDate() {
        let day: Date = Date(timeIntervalSince1970: 1_797_336_000)  // 15 December 2026, 12:00 UTC
        let utc: TimeZone = TimeZone(identifier: "UTC") ?? .current
        XCTAssertEqual(TemplateFields.dateText(day, locale: Locale(identifier: "en_GB"), timeZone: utc), "15 December 2026")
        XCTAssertEqual(TemplateFields.dateText(day, locale: Locale(identifier: "en_US"), timeZone: utc), "December 15, 2026")
    }

    /// A template fills its text and its subject and reports the fields about the other person it left.
    func testFillingATemplate() {
        let template: TemplateInfo = TemplateInfo(
            id: 1, name: "Intro", subject: "For {first name}", markdown: "Hi {first name},\n\n{my first name}", files: [])
        let mine: TemplateFieldValues = TemplateFieldValues([.myFirstName: "Gleb"])
        let waiting: FilledTemplate = TemplateFilling.fill(template, with: mine)
        XCTAssertEqual(waiting.markdown, "Hi {first name},\n\nGleb")
        XCTAssertEqual(waiting.subject, "For {first name}")
        XCTAssertEqual(waiting.waiting, [.firstName])
        let filled: FilledTemplate = TemplateFilling.fill(template, with: mine.merging(TemplateFieldValues([.firstName: "Anna"])))
        XCTAssertEqual(filled.markdown, "Hi Anna,\n\nGleb")
        XCTAssertEqual(filled.subject, "For Anna")
        XCTAssertEqual(filled.waiting, [])
    }

    /// The first person in To, with the name written with the address.
    func testFirstRecipient() {
        XCTAssertNil(TemplateFilling.firstRecipient(in: ""))
        XCTAssertNil(TemplateFilling.firstRecipient(in: "anna"))
        XCTAssertEqual(TemplateFilling.firstRecipient(in: "anna@example.com, bob@example.com")?.address, "anna@example.com")
        let named = TemplateFilling.firstRecipient(in: "\"Anna Petrova\" <anna@example.com>; bob@example.com")
        XCTAssertEqual(named?.displayName, "Anna Petrova")
        XCTAssertEqual(named?.address, "anna@example.com")
    }

    /// The answered message is the reply's quoted lines without their marks; a draft without a quote has none.
    func testQuotedMessage() {
        XCTAssertNil(TemplateFilling.quotedMessage(in: "Hello\n\nGleb"))
        XCTAssertEqual(
            TemplateFilling.quotedMessage(in: "Sure.\n\nOn Monday Anna wrote:\n> See you then.\n>\n> Thanks,\n> Anna"),
            "See you then.\n\nThanks,\nAnna")
    }

    /// The list's summary: the subject, the first line of the text, and the number of files.
    func testSummary() {
        let file: TemplateFileInfo = TemplateFileInfo(filename: "a.pdf", mime: "application/pdf", size: 1, key: "k")
        XCTAssertEqual(
            TemplateText.summary(
                of: TemplateInfo(
                    id: 1, name: "Meeting follow-up", subject: "Notes from our meeting",
                    markdown: "\nThanks for your time today. Here is what we agreed:\n\n- one", files: [])),
            "Notes from our meeting · Thanks for your time today. Here is what we agreed:")
        XCTAssertEqual(
            TemplateText.summary(of: TemplateInfo(id: 2, name: "A", subject: "", markdown: "Hello", files: [file])),
            "Hello · 1 file")
        XCTAssertEqual(
            TemplateText.summary(of: TemplateInfo(id: 3, name: "B", subject: " ", markdown: "Hello", files: [file, file, file])),
            "Hello · 3 files")
    }

    /// Templates sort by name without regard to case, as the store lists them.
    func testSorting() {
        let names: [String] = ["beta", "Alpha", "alpha 2", "Zed", "ábaco"]
        let sorted: [TemplateInfo] = TemplateText.sorted(
            names.enumerated().map { TemplateInfo(id: Int64($0.offset), name: $0.element, subject: "", markdown: "x", files: []) })
        XCTAssertEqual(sorted.map(\.name), ["Alpha", "alpha 2", "beta", "Zed", "ábaco"])
    }

    /// The compose menu: the templates by name, a separator and the two commands; "No templates yet" when there are none.
    func testMenuRows() {
        let one: TemplateInfo = TemplateInfo(id: 7, name: "Intro call", subject: "", markdown: "x", files: [])
        XCTAssertEqual(
            ComposeTemplates.menuRows([one]),
            [
                .item("template.7", "Intro call"), .separator("separator"), .item("save-as", "Save as Template…"),
                .item("edit", "Edit Templates…"),
            ])
        XCTAssertEqual(
            ComposeTemplates.menuRows([]),
            [
                .note("none", "No templates yet"), .separator("separator"), .item("save-as", "Save as Template…"),
                .item("edit", "Edit Templates…"),
            ])
    }

    /// The "Insert Field" menu: the six fields with their examples, a separator before the sender's.
    func testFieldMenuRows() {
        let rows: [TemplateFieldMenuRow] = TemplateField.allCases.map {
            TemplateFieldMenuRow(field: $0, example: $0 == .date ? "" : "x", startsGroup: $0 == .myFirstName)
        }
        let menu: [TextMenuRow] = TemplateEditorDialog.menuRows(rows)
        XCTAssertEqual(
            menu.map(\.title),
            ["Their First Name", "Their Full Name", "Their Email Address", "", "My First Name", "My Full Name", "Today’s Date"])
        XCTAssertEqual(menu[3].kind, .separator)
        XCTAssertEqual(menu[0].trailing, "x")
        XCTAssertNil(menu[6].trailing)
        XCTAssertEqual(TextMenuCard.height(of: menu), 10 + 6 * TextMenuCard.rowHeight + 9)
    }
}
