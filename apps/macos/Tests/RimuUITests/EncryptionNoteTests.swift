import RimuCore
import XCTest

@testable import RimuUI

/// The lock's popover and the cannot-open note of encrypted mail (Figma
/// "46 · Encrypted mail"), and the captions of the Encryption block.
final class EncryptionNoteTests: XCTestCase {
    /// One status of every kind, with the Figma sample values.
    private var everyStatus: [EncryptionStatus] {
        [
            .openedPgp(keyId: "9A3F62C17B0ED455"),
            .openedSmime(issuer: "Sectigo"),
            .noKey(kind: .pgp, address: "gleb@work.example"),
            .noKey(kind: .smime, address: "gleb@work.example"),
            .damaged,
        ]
    }

    /// Mail opened with a PGP key says so and shows the key id in groups of four.
    func testMailOpenedWithAKeyNamesTheKey() {
        let note: EncryptionNote = EncryptionNote(status: everyStatus[0])
        XCTAssertNil(note.bar)
        XCTAssertEqual(note.details?.heading, "ENCRYPTED")
        XCTAssertEqual(note.details?.text, "Opened with your key.")
        XCTAssertEqual(note.details?.label, "PGP key")
        XCTAssertEqual(note.details?.value, "9A3F 62C1 7B0E D455")
    }

    /// Mail opened with a certificate says so and names its issuer.
    func testMailOpenedWithACertificateNamesTheIssuer() {
        let note: EncryptionNote = EncryptionNote(status: everyStatus[1])
        XCTAssertNil(note.bar)
        XCTAssertEqual(note.details?.heading, "ENCRYPTED")
        XCTAssertEqual(note.details?.text, "Opened with your certificate.")
        XCTAssertEqual(note.details?.label, "Certificate")
        XCTAssertEqual(note.details?.value, "Sectigo")
    }

    /// Without a PGP key the note names the account and offers "Add Key…" for it.
    func testAMissingKeyOffersToAddOne() {
        let note: EncryptionNote = EncryptionNote(status: everyStatus[2])
        XCTAssertNil(note.details)
        XCTAssertEqual(note.bar?.summary, "Encrypted · no key for gleb@work.example")
        XCTAssertEqual(note.bar?.link, .addKey(address: "gleb@work.example"))
        XCTAssertEqual(note.bar?.link?.title, "Add Key…")
    }

    /// Without a certificate the note names the account and offers Keychain Access, where certificates come from.
    func testAMissingCertificateOffersKeychainAccess() {
        let note: EncryptionNote = EncryptionNote(status: everyStatus[3])
        XCTAssertEqual(note.bar?.summary, "Encrypted · no certificate for gleb@work.example")
        XCTAssertEqual(note.bar?.link, .openKeychainAccess)
        XCTAssertEqual(note.bar?.link?.title, "Open Keychain Access")
    }

    /// A message opened from a file belongs to no account: no address, no link.
    func testAMessageOfNoAccountNamesNoAddress() {
        let pgp: EncryptionNote = EncryptionNote(status: .noKey(kind: .pgp, address: ""))
        XCTAssertEqual(pgp.bar?.summary, "Encrypted · no key")
        XCTAssertNil(pgp.bar?.link)
        let smime: EncryptionNote = EncryptionNote(status: .noKey(kind: .smime, address: ""))
        XCTAssertEqual(smime.bar?.summary, "Encrypted · no certificate")
    }

    /// Damaged mail says only that, with no link.
    func testDamagedMailSaysSo() {
        let note: EncryptionNote = EncryptionNote(status: everyStatus[4])
        XCTAssertEqual(note.bar?.summary, "Encrypted · damaged")
        XCTAssertNil(note.bar?.link)
    }

    /// Every status gives either the lock or the note, never both and never neither.
    func testEveryStatusIsALockOrANote() {
        for status in everyStatus {
            let note: EncryptionNote = EncryptionNote(status: status)
            XCTAssertNotEqual(note.details == nil, note.bar == nil, "\(status)")
        }
    }

    /// An opened message is titled by the subject inside it; an unopened one, and one already listed by it, keep the row's.
    func testTheSubjectInsideTitlesAnOpenedMessage() {
        XCTAssertEqual(
            EncryptionNote.subjectInside(status: everyStatus[0], inside: "Contract", listed: "..."), "Contract")
        XCTAssertEqual(
            EncryptionNote.subjectInside(status: everyStatus[1], inside: "Contract", listed: "..."), "Contract")
        XCTAssertNil(EncryptionNote.subjectInside(status: everyStatus[0], inside: "Contract", listed: "Contract"))
        XCTAssertNil(EncryptionNote.subjectInside(status: everyStatus[0], inside: "", listed: "..."))
        XCTAssertNil(EncryptionNote.subjectInside(status: everyStatus[2], inside: "Contract", listed: "..."))
        XCTAssertNil(EncryptionNote.subjectInside(status: everyStatus[4], inside: "Contract", listed: "..."))
        XCTAssertNil(EncryptionNote.subjectInside(status: nil, inside: "Contract", listed: "..."))
    }

    /// The Encryption block's captions, as in the Figma frames.
    func testSettingsCaptions() {
        XCTAssertEqual(EncryptionText.keyCaption(nil), "None")
        let key: PgpKeyInfo = PgpKeyInfo(
            keyId: "9A3F62C17B0ED455", fingerprint: "", emails: ["gleb@work.example"], publicArmored: "")
        XCTAssertEqual(EncryptionText.keyCaption(key), "9A3F 62C1 7B0E D455")
        XCTAssertEqual(EncryptionText.certificateCaption(nil), "None in Keychain")
        let day: (Int64) -> String = { _ in "3 Mar 2027" }
        XCTAssertEqual(
            EncryptionText.certificateCaption(OwnSmimeCertificate(issuer: "Sectigo", notAfter: 1), day: day),
            "Sectigo · until 3 Mar 2027")
        XCTAssertEqual(
            EncryptionText.certificateCaption(OwnSmimeCertificate(issuer: "", notAfter: 1), day: day), "until 3 Mar 2027")
        XCTAssertEqual(EncryptionText.exportName(for: "gleb@work.example"), "gleb@work.example.asc")
    }

    /// The "PGP key" row's links: two to get a key without one, two for the key with one.
    func testKeyRowLinks() {
        XCTAssertEqual(PgpKeyAction.actions(hasKey: false).map(\.title), ["Import…", "Generate"])
        XCTAssertEqual(PgpKeyAction.actions(hasKey: true).map(\.title), ["Export Public Key…", "Remove…"])
        XCTAssertEqual(Set(PgpKeyAction.allCases.map(\.title)).count, PgpKeyAction.allCases.count)
    }
}
