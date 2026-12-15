import Foundation
import XCTest

@testable import RimuUI

/// Tests of the words, file names and raw text of the message source view.
final class MessageSourceTextTests: XCTestCase {
    // MARK: Copy text and captions

    /// Headers copy as "Name: value" lines in their order, duplicates kept, with no trailing newline.
    func testHeadersTextKeepsOrderAndDuplicates() {
        let headers: [SourceHeader] = [
            SourceHeader(name: "Received", value: "from a"),
            SourceHeader(name: "Subject", value: "Hello"),
            SourceHeader(name: "Received", value: "from b"),
        ]
        let text: String = MessageSourceText.headersText(headers)
        XCTAssertEqual(text, "Received: from a\nSubject: Hello\nReceived: from b")
    }

    /// No headers copy as an empty string.
    func testHeadersTextOfNoHeadersIsEmpty() {
        XCTAssertEqual(MessageSourceText.headersText([]), "")
    }

    /// The caption names none, one and many headers.
    func testHeadersCaption() {
        XCTAssertEqual(MessageSourceText.headersCaption(count: 0), "No headers")
        XCTAssertEqual(MessageSourceText.headersCaption(count: 1), "1 header")
        XCTAssertEqual(MessageSourceText.headersCaption(count: 12), "12 headers, in the order they arrived")
    }

    /// The raw caption and the cut notice have their exact wording.
    func testRawCaptionAndCutNotice() {
        XCTAssertEqual(
            MessageSourceText.rawCaption(size: "186 KB"), "The message as it was delivered · 186 KB")
        XCTAssertEqual(
            MessageSourceText.cutNotice(shown: "1 MB", total: "14 MB"),
            "Showing the first 1 MB of 14 MB. Save the message to see all of it.")
    }

    // MARK: File names

    /// A plain subject keeps its words and gets ".eml".
    func testFileNameKeepsPlainSubject() {
        XCTAssertEqual(
            MessageSourceText.fileName(subject: "Invoice #2026-114 for November"),
            "Invoice #2026-114 for November.eml")
    }

    /// A colon becomes a space and runs of spaces collapse.
    func testFileNameReplacesColon() {
        XCTAssertEqual(MessageSourceText.fileName(subject: "Re: Q1 roadmap draft"), "Re Q1 roadmap draft.eml")
    }

    /// Slashes, backslashes and control characters become spaces.
    func testFileNameReplacesSeparatorsAndControls() {
        XCTAssertEqual(MessageSourceText.fileName(subject: "a/b\\c"), "a b c.eml")
        XCTAssertEqual(MessageSourceText.fileName(subject: "a\nb\tc\u{0}d"), "a b c d.eml")
    }

    /// An empty subject, or one with nothing but separators, is "Untitled".
    func testFileNameWithNothingLeftIsUntitled() {
        XCTAssertEqual(MessageSourceText.fileName(subject: ""), "Untitled.eml")
        XCTAssertEqual(MessageSourceText.fileName(subject: "///"), "Untitled.eml")
        XCTAssertEqual(MessageSourceText.fileName(subject: " . . "), "Untitled.eml")
    }

    /// Leading dots and spaces are dropped so the file is not hidden.
    func testFileNameDropsLeadingDots() {
        XCTAssertEqual(MessageSourceText.fileName(subject: "  ...hidden "), "hidden.eml")
    }

    /// A long subject is cut to 120 characters plus the extension.
    func testFileNameIsCapped() {
        let subject: String = String(repeating: "ab ", count: 100)
        let name: String = MessageSourceText.fileName(subject: subject)
        XCTAssertEqual(name.count, 123)
        XCTAssertTrue(name.hasSuffix("b.eml") || name.hasSuffix("a.eml"))
        let solid: String = MessageSourceText.fileName(subject: String(repeating: "x", count: 300))
        XCTAssertEqual(solid.count, 124)
        XCTAssertTrue(solid.hasSuffix("x.eml"))
    }

    // MARK: Raw message text

    /// Short data is shown whole and not cut.
    func testShortDataIsNotCut() {
        let raw: RawMessageText = RawMessageText(data: Data("Subject: Hi\n\nBody".utf8))
        XCTAssertEqual(raw.text, "Subject: Hi\n\nBody")
        XCTAssertEqual(raw.shownBytes, 17)
        XCTAssertEqual(raw.totalBytes, 17)
        XCTAssertFalse(raw.isCut)
    }

    /// CRLF and a lone CR both become "\n".
    func testLineEndsAreNormalised() {
        let raw: RawMessageText = RawMessageText(data: Data("a\r\nb\rc\nd\r\r\ne".utf8))
        XCTAssertEqual(raw.text, "a\nb\nc\nd\n\ne")
    }

    /// Data longer than the limit is cut at the limit.
    func testCutAtLimit() {
        let raw: RawMessageText = RawMessageText(data: Data("abcdefghij".utf8), limit: 4)
        XCTAssertEqual(raw.text, "abcd")
        XCTAssertEqual(raw.shownBytes, 4)
        XCTAssertEqual(raw.totalBytes, 10)
        XCTAssertTrue(raw.isCut)
    }

    /// A cut inside "é" backs up to its start.
    func testCutInsideTwoByteSequenceBacksUp() {
        let raw: RawMessageText = RawMessageText(data: Data("abé!".utf8), limit: 3)
        XCTAssertEqual(raw.text, "ab")
        XCTAssertEqual(raw.shownBytes, 2)
        XCTAssertTrue(raw.isCut)
        let whole: RawMessageText = RawMessageText(data: Data("abé!".utf8), limit: 4)
        XCTAssertEqual(whole.text, "abé")
        XCTAssertEqual(whole.shownBytes, 4)
    }

    /// A cut inside a 4-byte emoji backs up to its start, whichever byte it falls on.
    func testCutInsideFourByteSequenceBacksUp() {
        let data: Data = Data("a😀b".utf8)
        for limit: Int in 2...4 {
            let raw: RawMessageText = RawMessageText(data: data, limit: limit)
            XCTAssertEqual(raw.text, "a", "limit \(limit)")
            XCTAssertEqual(raw.shownBytes, 1, "limit \(limit)")
        }
        let whole: RawMessageText = RawMessageText(data: data, limit: 5)
        XCTAssertEqual(whole.text, "a😀")
        XCTAssertEqual(whole.shownBytes, 5)
    }

    /// Invalid bytes become U+FFFD and nothing crashes.
    func testInvalidUTF8IsReplaced() {
        let ff: RawMessageText = RawMessageText(data: Data([0x61, 0xFF, 0x62]))
        XCTAssertEqual(ff.text, "a\u{FFFD}b")
        let lone: RawMessageText = RawMessageText(data: Data([0x61, 0xC3]))
        XCTAssertEqual(lone.text, "a\u{FFFD}")
        XCTAssertFalse(lone.isCut)
        let onlyFF: RawMessageText = RawMessageText(data: Data(repeating: 0xFF, count: 10), limit: 4)
        XCTAssertEqual(onlyFF.text, String(repeating: "\u{FFFD}", count: 4))
        XCTAssertEqual(onlyFF.shownBytes, 4)
    }

    /// Empty data and a limit of 0 give empty text.
    func testEmptyDataAndZeroLimit() {
        let empty: RawMessageText = RawMessageText(data: Data())
        XCTAssertEqual(empty.text, "")
        XCTAssertEqual(empty.totalBytes, 0)
        XCTAssertFalse(empty.isCut)
        let zero: RawMessageText = RawMessageText(data: Data("abc".utf8), limit: 0)
        XCTAssertEqual(zero.text, "")
        XCTAssertEqual(zero.shownBytes, 0)
        XCTAssertTrue(zero.isCut)
    }

    // MARK: Dimmed ranges

    /// The text each dimmed range covers, in order.
    ///
    /// - Parameter raw: The raw message.
    /// - Returns: The substrings of its text under the dimmed ranges.
    private func dimmedPieces(_ raw: RawMessageText) -> [String] {
        let nsText: NSString = raw.text as NSString
        return raw.dimmedRanges().map { (range: NSRange) -> String in
            nsText.substring(with: range)
        }
    }

    /// Header names and boundary lines of a multipart message are dimmed; folded lines and bodies are not.
    func testDimmedRangesOfMultipartMessage() {
        let message: String = [
            "Received: from mx.example.org",
            " by mail.example.com; Mon, 1 Dec 2026: 10:00",
            "Subject: Report",
            "Content-Type: multipart/mixed; boundary=\"=_b1_4f2a9c\"",
            "",
            "Preamble: not a header",
            "--=_b1_4f2a9c",
            "Content-Type: text/plain",
            "Content-Transfer-Encoding: 7bit",
            "",
            "Note: see attached",
            "--=_b1_4f2a9c",
            "Content-Type: application/pdf",
            "Content-Disposition: attachment; filename=\"a.pdf\"",
            "",
            "JVBERi0xLjQK",
            "bGluZTI=",
            "--=_b1_4f2a9c--",
            "",
        ].joined(separator: "\r\n")
        let raw: RawMessageText = RawMessageText(data: Data(message.utf8))
        XCTAssertEqual(
            dimmedPieces(raw),
            [
                "Received:",
                "Subject:",
                "Content-Type:",
                "--=_b1_4f2a9c",
                "Content-Type:",
                "Content-Transfer-Encoding:",
                "--=_b1_4f2a9c",
                "Content-Type:",
                "Content-Disposition:",
                "--=_b1_4f2a9c--",
            ])
    }

    /// A nested multipart with an unquoted boundary is followed, and trailing blanks on a boundary line are ignored.
    func testDimmedRangesOfNestedMultipart() {
        let message: String = [
            "Content-Type: multipart/mixed; boundary=outer",
            "",
            "--outer",
            "Content-Type: multipart/alternative;",
            "  BOUNDARY=inner; charset=utf-8",
            "",
            "--inner ",
            "Content-Type: text/plain",
            "",
            "plain",
            "--inner",
            "Content-Type: text/html",
            "",
            "<p>x</p>",
            "--inner--",
            "--outer--",
        ].joined(separator: "\n")
        let raw: RawMessageText = RawMessageText(data: Data(message.utf8))
        XCTAssertEqual(
            dimmedPieces(raw),
            [
                "Content-Type:",
                "--outer",
                "Content-Type:",
                "--inner ",
                "Content-Type:",
                "--inner",
                "Content-Type:",
                "--inner--",
                "--outer--",
            ])
    }

    /// Without a boundary only the top header names are dimmed, and a "--" line in the body is left alone.
    func testDimmedRangesWithoutBoundary() {
        let message: String = [
            "From: a@example.com",
            "Hi there: yes",
            "Subject: Plain",
            "",
            "Body: text",
            "--not-a-boundary",
            "--",
        ].joined(separator: "\n")
        let raw: RawMessageText = RawMessageText(data: Data(message.utf8))
        XCTAssertEqual(dimmedPieces(raw), ["From:", "Subject:"])
    }

    /// Ranges count UTF-16 units, so text before them that is outside the basic plane shifts them correctly.
    func testDimmedRangesAreUTF16() {
        let message: String = "Subject: 😀\nX-Note: é\n\nbody"
        let raw: RawMessageText = RawMessageText(data: Data(message.utf8))
        XCTAssertEqual(dimmedPieces(raw), ["Subject:", "X-Note:"])
        XCTAssertEqual(raw.dimmedRanges().last?.location, 12)
    }

    /// An empty message has nothing to dim.
    func testDimmedRangesOfEmptyMessage() {
        XCTAssertEqual(RawMessageText(data: Data()).dimmedRanges(), [])
    }

    /// About 1 MB of base64 lines is handled; the test only checks that the call returns the part's boundaries.
    func testDimmedRangesOfLargeBase64Message() {
        var message: String = "Content-Type: multipart/mixed; boundary=\"zz\"\n\n--zz\nContent-Type: image/png\n\n"
        let line: String = String(repeating: "QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVo", count: 2)
        for _ in 0..<14_500 {
            message += line + "\n"
        }
        message += "--zz--\n"
        let raw: RawMessageText = RawMessageText(data: Data(message.utf8))
        XCTAssertGreaterThan(raw.totalBytes, 1_000_000)
        XCTAssertEqual(dimmedPieces(raw), ["Content-Type:", "--zz", "Content-Type:", "--zz--"])
    }
}
