import XCTest

@testable import RimuUI

/// Reading `mailto:` links (RFC 6068), hostile ones included.
final class MailtoLinkTests: XCTestCase {
    /// One address, and the empty link.
    func testAnAddressAndTheEmptyLink() {
        XCTAssertEqual(MailtoLink.parse("mailto:anna@example.com"), MailtoLink(to: ["anna@example.com"]))
        XCTAssertEqual(MailtoLink.parse("mailto:"), MailtoLink())
        XCTAssertEqual(MailtoLink.parse("MAILTO:anna@example.com"), MailtoLink(to: ["anna@example.com"]))
        XCTAssertEqual(MailtoLink.parse(URL(string: "mailto:anna@example.com")!), MailtoLink(to: ["anna@example.com"]))
    }

    /// Other schemes and text that is no link are refused.
    func testOtherSchemesAreNotLinks() {
        for text in ["https://example.com", "mail:anna@example.com", "", "mailto", "javascript:alert(1)", " mailto:a@b.c"] {
            XCTAssertNil(MailtoLink.parse(text), text)
        }
    }

    /// Every field the RFC's examples use.
    func testRecipientsSubjectAndBody() {
        let link: MailtoLink? = MailtoLink.parse(
            "mailto:anna@example.com,ben@example.com?to=carl@example.com&cc=dora@example.com,eve@example.com"
                + "&bcc=fred@example.com&subject=Friday%20plans&body=First%20line%0D%0ASecond%20line")
        XCTAssertEqual(
            link,
            MailtoLink(
                to: ["anna@example.com", "ben@example.com", "carl@example.com"],
                cc: ["dora@example.com", "eve@example.com"],
                bcc: ["fred@example.com"],
                subject: "Friday plans",
                body: "First line\nSecond line"))
    }

    /// Field names in any case; the first subject and body count; fields repeat for recipients.
    func testFieldNamesRepeatsAndCase() {
        let link: MailtoLink? = MailtoLink.parse("mailto:?TO=a@x.org&To=b@x.org&SUBJECT=One&subject=Two&Body=first&body=second&CC=c@x.org")
        XCTAssertEqual(link, MailtoLink(to: ["a@x.org", "b@x.org"], cc: ["c@x.org"], subject: "One", body: "first"))
    }

    /// Percent-encoding: UTF-8 text, a literal plus, an encoded comma, ampersand and question mark.
    func testPercentDecoding() {
        let link: MailtoLink? = MailtoLink.parse(
            "mailto:%22Doe%2C%20Jane%22%20%3Cjane@example.com%3E,user+tag@example.com"
                + "?subject=%D0%9F%D1%80%D0%B8%D0%B2%D0%B5%D1%82%20caf%C3%A9%20%E2%98%95&body=a+b%20%26%20c%3F%3D%25")
        XCTAssertEqual(link?.to, ["\"Doe, Jane\" <jane@example.com>", "user+tag@example.com"])
        XCTAssertEqual(link?.subject, "Привет café ☕")
        XCTAssertEqual(link?.body, "a+b & c?=%")
    }

    /// Unencoded international text and a fragment.
    func testUnencodedTextAndFragment() {
        let link: MailtoLink? = MailtoLink.parse("mailto:jörg@exämple.de?subject=Grüße#section")
        XCTAssertEqual(link, MailtoLink(to: ["jörg@exämple.de"], subject: "Grüße"))
    }

    /// Headers a link must not set are ignored, whatever their case or encoding.
    func testOtherHeaderFieldsAreIgnored() {
        let link: MailtoLink? = MailtoLink.parse(
            "mailto:a@x.org?from=boss@x.org&attach=/etc/passwd&Attachment=~/.ssh/id_rsa&in-reply-to=%3Cid@x%3E"
                + "&reply-to=evil@x.org&%61ttach=/etc/hosts&x-mailer=y&subject=Hi")
        XCTAssertEqual(link, MailtoLink(to: ["a@x.org"], subject: "Hi"))
    }

    /// A line break cannot add a header through the subject or an address.
    func testHeaderInjectionIsFlattened() {
        let link: MailtoLink? = MailtoLink.parse(
            "mailto:a@x.org%0D%0ABcc:%20spy@x.org?subject=Hi%0D%0ABcc:%20spy@x.org%0A&cc=b@x.org%0ATo:c@x.org")
        XCTAssertEqual(link?.to, ["a@x.org  Bcc: spy@x.org"])
        XCTAssertEqual(link?.subject, "Hi  Bcc: spy@x.org")
        XCTAssertEqual(link?.cc, ["b@x.org To:c@x.org"])
        XCTAssertEqual(link?.bcc, [])
    }

    /// Control characters and characters that hide or reorder text are removed.
    func testControlAndDisguisingCharactersAreRemoved() {
        let link: MailtoLink? = MailtoLink.parse(
            "mailto:a%00%07@x.org,%E2%80%AEgro.x@b?subject=A%1B%5B31m%E2%80%8BB%7F&body=one%00%0Btwo%09three%0Dfour%E2%80%AE")
        XCTAssertEqual(link?.to, ["a@x.org", "gro.x@b"])
        XCTAssertEqual(link?.subject, "A[31mB")
        XCTAssertEqual(link?.body, "onetwo\tthree\nfour")
    }

    /// Malformed escapes and bytes that are not UTF-8 drop that value only.
    func testMalformedValuesAreDropped() {
        let link: MailtoLink? = MailtoLink.parse("mailto:a@x.org,%ZZ@x.org,%FF%FE@x.org?subject=%E2%28%A1&body=ok&cc=%&bcc=b@x.org")
        XCTAssertEqual(link, MailtoLink(to: ["a@x.org"], bcc: ["b@x.org"], body: "ok"))
    }

    /// Empty items, stray separators and fields without a value.
    func testEmptyItemsAndStraySeparators() {
        let link: MailtoLink? = MailtoLink.parse("mailto:,,a@x.org,%20,?&&subject&=x&to=,&cc=&body=")
        XCTAssertEqual(link, MailtoLink(to: ["a@x.org"]))
        XCTAssertEqual(MailtoLink.parse("mailto:a@x.org?subject=a=b?c"), MailtoLink(to: ["a@x.org"], subject: "a=b?c"))
    }

    /// A link too long to be honest is refused, and recipient lists are capped.
    func testLengthAndCountLimits() {
        let long: String = "mailto:a@x.org?body=" + String(repeating: "x", count: MailtoLink.maxLength)
        XCTAssertNil(MailtoLink.parse(long))
        let many: String = "mailto:" + (0..<500).map { "u\($0)@x.org" }.joined(separator: ",")
        XCTAssertEqual(MailtoLink.parse(many)?.to.count, MailtoLink.maxAddresses)
    }
}
