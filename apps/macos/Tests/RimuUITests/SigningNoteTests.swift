import RimuCore
import XCTest

@testable import RimuUI

/// The mark and popover words of signed mail (Figma "45 · Signed mail").
final class SigningNoteTests: XCTestCase {
    /// A fixed day writer, so the words do not depend on the system's region.
    ///
    /// - Parameter seconds: The date as Unix seconds.
    /// - Returns: "day <seconds>".
    private func day(_ seconds: Int64) -> String {
        "day \(seconds)"
    }

    /// One status of every kind, with the Figma sample values.
    private var everyStatus: [SigningStatus] {
        [
            .smimeValid(signer: "anna@petrova.studio", issuer: "Sectigo", validUntil: 7),
            .pgpValid(signer: "anna@petrova.studio", keyId: "41C7D0B39E158F2A", keyFrom: .senderMail),
            .invalid,
            .otherAddress(signer: "billing@petrova.example", from: "anna@petrova.studio"),
            .untrusted(issuer: "Petrova Studio CA"),
            .expired(expired: 9),
            .noKey(from: "anna@petrova.studio"),
            .notChecked(reason: .unreadable),
            .notChecked(reason: .weakHash),
            .notChecked(reason: .futureDate),
            .notChecked(reason: .expired),
            .notChecked(reason: .noKeyHistory),
            .notChecked(reason: .keyNotGood),
            .pgpValid(signer: "anna@petrova.studio", keyId: "41C7D0B39E158F2A", keyFrom: .ownKey),
        ]
    }

    /// The user's own mail, checked with the key in Settings, is green: the
    /// key's owner is known, so there is no "Identity" row.
    func testOwnMailSignedWithTheOwnKeyIsGreen() {
        let status: SigningStatus = .pgpValid(
            signer: "anna@petrova.studio", keyId: "41C7D0B39E158F2A", keyFrom: .ownKey)
        let note: SigningNote = SigningNote(status: status, day: day)
        XCTAssertEqual(note.mark, .signed)
        XCTAssertEqual(note.heading, "SIGNED")
        XCTAssertEqual(note.text, "anna@petrova.studio")
        XCTAssertEqual(note.rows.map(\.label), ["PGP key", "Key from"])
        XCTAssertEqual(note.rows.map(\.value), ["41C7 D0B3 9E15 8F2A", "Your settings"])
    }

    /// A signature that holds is green, names the signer and lists its certificate or key.
    func testAGoodSignatureNamesTheSignerAndItsCertificateOrKey() {
        let smime: SigningNote = SigningNote(status: everyStatus[0], day: day)
        XCTAssertEqual(smime.mark, .signed)
        XCTAssertEqual(smime.heading, "SIGNED")
        XCTAssertEqual(smime.text, "anna@petrova.studio")
        XCTAssertEqual(smime.rows.map(\.label), ["Certificate", "Valid until"])
        XCTAssertEqual(smime.rows.map(\.value), ["Sectigo", "day 7"])

        // A PGP key learned from the sender's own mail: the signature
        // holds, and the seal is neutral because nobody vouches for the key.
        let pgp: SigningNote = SigningNote(status: everyStatus[1], day: day)
        XCTAssertEqual(pgp.mark, .signedUnverified)
        XCTAssertEqual(pgp.heading, "VALID SIGNATURE")
        XCTAssertEqual(pgp.text, "anna@petrova.studio")
        XCTAssertEqual(pgp.rows.map(\.label), ["PGP key", "Key from", "Identity"])
        XCTAssertEqual(pgp.rows.map(\.value), ["41C7 D0B3 9E15 8F2A", "This sender's mail", "Not verified"])
    }

    /// Each problem is red, says what is wrong and has no rows.
    func testEachProblemSaysWhatIsWrong() {
        let expected: [(SigningStatus, String, String)] = [
            (everyStatus[2], "SIGNATURE NOT VALID", "This message was changed after it was signed."),
            (everyStatus[3], "SIGNED BY ANOTHER ADDRESS", "Signed by billing@petrova.example, not by anna@petrova.studio."),
            (everyStatus[4], "CERTIFICATE NOT TRUSTED", "This Mac does not trust the issuer, Petrova Studio CA."),
            (everyStatus[5], "CERTIFICATE EXPIRED", "The certificate expired on day 9."),
        ]
        for (status, heading, text) in expected {
            let note: SigningNote = SigningNote(status: status, day: day)
            XCTAssertEqual(note.mark, .problem, heading)
            XCTAssertEqual(note.heading, heading)
            XCTAssertEqual(note.text, text)
            XCTAssertTrue(note.rows.isEmpty, heading)
        }
        XCTAssertEqual(SigningNote(status: .untrusted(issuer: ""), day: day).text, "This Mac does not trust the issuer.")
    }

    /// Without a key the mark is grey, and the popover says that the message
    /// is signed and that nothing can verify it.
    func testWithoutAKeyTheMessageIsSignedAndNotVerified() {
        let note: SigningNote = SigningNote(status: everyStatus[6], day: day)
        XCTAssertEqual(note.mark, .unchecked)
        XCTAssertEqual(note.heading, "SIGNED, NOT VERIFIED")
        XCTAssertEqual(note.text, "This message is signed, but there is no key for anna@petrova.studio to verify it.")
        XCTAssertTrue(note.rows.isEmpty)
    }

    /// A signature passed over for a reason of its own is grey, says the
    /// reason, and does not say that a key is missing.
    func testASignaturePassedOverSaysWhy() {
        let expected: [(SigningUnchecked, String)] = [
            (.unreadable, "The signature cannot be read."),
            (.weakHash, "The signature uses an outdated method."),
            (.futureDate, "The signature is dated in the future."),
            (.expired, "The signature has expired."),
            (.noKeyHistory, "Rimu's copy of the sender's key is newer than this message."),
            (.keyNotGood, "The sender's key was not valid when this was signed."),
        ]
        for (reason, text) in expected {
            let note: SigningNote = SigningNote(status: .notChecked(reason: reason), day: day)
            XCTAssertEqual(note.mark, .unchecked, text)
            XCTAssertEqual(note.heading, "SIGNED, NOT VERIFIED")
            XCTAssertEqual(note.text, text)
            XCTAssertFalse(note.text.contains("no key"), text)
            XCTAssertTrue(note.rows.isEmpty, text)
        }
    }

    /// Every status has a title (the mark's accessibility label) and text.
    func testEveryStatusHasWords() {
        for status in everyStatus {
            let note: SigningNote = SigningNote(status: status, day: day)
            XCTAssertFalse(note.title.isEmpty)
            XCTAssertFalse(note.text.isEmpty)
            XCTAssertEqual(note.heading, note.title.uppercased())
        }
    }

    /// Key ids are written in groups of four, whatever their length.
    func testKeyIDsAreGroupedInFours() {
        XCTAssertEqual(SigningNote.grouped("41C7D0B39E158F2A"), "41C7 D0B3 9E15 8F2A")
        XCTAssertEqual(SigningNote.grouped("ABCDE"), "ABCD E")
        XCTAssertEqual(SigningNote.grouped(""), "")
    }

    /// Only a missing key offers "Add Key…", for the sender.
    func testOnlyAMissingKeyCanBeAdded() {
        for status in everyStatus {
            let note: SigningNote = SigningNote(status: status)
            if case .noKey(let from) = status {
                XCTAssertEqual(note.addKeyAddress, from)
            } else {
                XCTAssertNil(note.addKeyAddress, "\(status)")
            }
        }
    }

    /// A key from a file vouches for nobody's identity, as one from mail.
    func testAKeyFromAFileIsNotVerified() {
        let note: SigningNote = SigningNote(
            status: .pgpValid(signer: "anna@petrova.studio", keyId: "41C7D0B39E158F2A", keyFrom: .file))
        XCTAssertEqual(note.mark, .signedUnverified)
        XCTAssertEqual(note.rows.map(\.value), ["41C7 D0B3 9E15 8F2A", "A file you added", "Not verified"])
    }

    /// The default day is the system's abbreviated date, with no time.
    func testTheDefaultDayHasNoTime() {
        let written: String = SigningNote.day(1_804_075_200)
        XCTAssertTrue(written.contains("2027"), written)
        XCTAssertFalse(written.contains(":"), written)
    }

    /// The signature popover is open for one message at a time and closes every other popover.
    @MainActor
    func testTheSigningPopoverIsTheOnlyOneOpen() {
        let reader: ReaderModel = ReaderModel(service: FakeMailService())
        reader.toggleWhy(for: 1)
        reader.toggleSigning(for: 1)
        XCTAssertEqual(reader.signingPopover, 1)
        XCTAssertNil(reader.whyPopover)
        reader.toggleSigning(for: 2)
        XCTAssertEqual(reader.signingPopover, 2)
        reader.toggleSigning(for: 2)
        XCTAssertNil(reader.signingPopover)
        reader.toggleSigning(for: 3)
        reader.toggleTrackers(for: 3)
        XCTAssertNil(reader.signingPopover, "another popover closes it")
        reader.toggleSigning(for: 3)
        reader.closeSigning()
        XCTAssertNil(reader.signingPopover)
    }

    /// A popover hangs from its mark, ends at the card's trailing edge when
    /// the mark is too far right, and never starts left of the card.
    func testACardPopoverStaysInsideTheCard() {
        XCTAssertEqual(CardPopoverPlace.leading(wanted: 100, width: 300, cardWidth: 800), 100)
        XCTAssertEqual(CardPopoverPlace.leading(wanted: 600, width: 300, cardWidth: 800), 500)
        XCTAssertEqual(CardPopoverPlace.leading(wanted: 600, width: 900, cardWidth: 800), 0)
        XCTAssertEqual(CardPopoverPlace.leading(wanted: -20, width: 300, cardWidth: 800), 0)
    }
}
