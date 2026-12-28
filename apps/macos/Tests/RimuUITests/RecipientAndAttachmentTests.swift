import AppKit
import Foundation
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// Recipient tokens and autocomplete, compose keys and Zen, attachment files
/// and risky types, and the traffic-light placement maths.
@MainActor
final class RecipientAndAttachmentTests: XCTestCase {
    /// A fake with one account and an address book.
    ///
    /// - Returns: The fake.
    private func makeService() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        service.setAddressBook([
            Person(name: "Anna Petrova", email: "anna@petrova.studio"),
            Person(name: "Annika Berg", email: "annika@example.org"),
            Person(name: nil, email: "bob@example.com"),
        ])
        return service
    }

    /// A compose model over the fake with no debounces.
    ///
    /// - Parameters:
    ///   - service: The fake.
    ///   - suggestionDebounce: The suggestion debounce.
    /// - Returns: The model.
    private func makeCompose(_ service: FakeMailService, suggestionDebounce: Duration = .zero) -> ComposeModel {
        ComposeModel(
            draft: ComposeDraft(accountID: 1),
            accounts: (try? service.accounts()) ?? [],
            initialFocus: .to,
            service: service,
            previewDebounce: .zero,
            suggestionDebounce: suggestionDebounce
        )
    }

    // MARK: Tokens

    /// The token under the cursor is the text after the last separator.
    func testTokenExtraction() {
        XCTAssertEqual(RecipientTokens.trailing(""), "")
        XCTAssertEqual(RecipientTokens.trailing("ann"), "ann")
        XCTAssertEqual(RecipientTokens.trailing("a@x.org, an"), "an")
        XCTAssertEqual(RecipientTokens.trailing("a@x.org;  bo"), "bo")
        XCTAssertEqual(RecipientTokens.trailing("a@x.org, "), "")
        XCTAssertEqual(RecipientTokens.committed("a@x.org, b@y.org, c"), ["a@x.org", "b@y.org"])
        XCTAssertEqual(RecipientTokens.committed("a@x.org"), [])
        XCTAssertEqual(RecipientTokens.replacingTrailing(in: "a@x.org, b", with: "bo"), "a@x.org, bo")
        XCTAssertEqual(RecipientTokens.replacingTrailing(in: "b", with: "bo"), "bo")
    }

    /// Accepting inserts the plain address followed by ", "; removing keeps the token.
    func testAcceptAndRemove() {
        XCTAssertEqual(RecipientTokens.accepting("anna@x.org", in: "an"), "anna@x.org, ")
        XCTAssertEqual(RecipientTokens.accepting("anna@x.org", in: "bob@y.org, an"), "bob@y.org, anna@x.org, ")
        XCTAssertEqual(RecipientTokens.removing(at: 0, in: "bob@y.org, anna@x.org, ca"), "anna@x.org, ca")
        XCTAssertEqual(RecipientTokens.removing(at: 5, in: "bob@y.org, "), "bob@y.org, ")
    }

    // MARK: Autocomplete

    /// Typing suggests for the token (off the main thread); Return accepts the
    /// highlighted one as a plain address and shows the name on its chip.
    func testSuggestionsAndAcceptance() async {
        let service: FakeMailService = makeService()
        let compose: ComposeModel = makeCompose(service)

        compose.setTyping("ann", in: .to)
        await compose.suggester.task?.value

        XCTAssertEqual(compose.suggester.suggestions.map(\.email), ["anna@petrova.studio", "annika@example.org"])
        XCTAssertEqual(compose.suggester.field, .to)
        XCTAssertEqual(compose.handle(.down), .handled)
        XCTAssertEqual(compose.suggester.selected?.email, "annika@example.org")
        XCTAssertEqual(compose.handle(.up), .handled)

        XCTAssertEqual(compose.handle(.accept), .handled)
        XCTAssertEqual(compose.draft.to, "anna@petrova.studio, ")
        XCTAssertEqual(compose.chips(in: .to).map(\.label), ["Anna Petrova"])
        XCTAssertFalse(compose.suggester.isShowing)
        XCTAssertEqual(compose.draft.info().to, ["anna@petrova.studio"])

        compose.setTyping("ann", in: .to)
        await compose.suggester.task?.value
        XCTAssertEqual(compose.suggester.suggestions.map(\.email), ["annika@example.org"], "already added people are left out")
        XCTAssertEqual(service.mainThreadCalls, 1, "only the test's own accounts() call ran on the main thread")
    }

    /// Two addresses that differ only in how an accented letter is written are
    /// two people, and neither is suggested again.
    func testSuggestionsLeaveOutBothSpellings() async {
        let service: FakeMailService = makeService()
        let spellings: [String] = ["r\u{e9}mi@example.test", "re\u{301}mi@example.test"]
        service.setAddressBook(spellings.map { Person(name: nil, email: $0) })
        let compose: ComposeModel = makeCompose(service)
        compose.setTyping("r", in: .bcc)
        await compose.suggester.task?.value
        XCTAssertEqual(compose.suggester.suggestions.map { Array($0.email.utf8) }, spellings.map { Array($0.utf8) })

        compose.setTyping("\(spellings[0]), ", in: .to)
        compose.setTyping("\(spellings[1]), ", in: .cc)
        compose.setTyping("r", in: .bcc)
        await compose.suggester.task?.value
        XCTAssertEqual(compose.suggester.suggestions, [])
    }

    /// Esc hides suggestions first and only then asks to close; Tab accepts.
    func testEscapeAndTab() async {
        let service: FakeMailService = makeService()
        let compose: ComposeModel = makeCompose(service)
        compose.setTyping("bob", in: .cc)
        await compose.suggester.task?.value
        XCTAssertTrue(compose.suggester.isShowing)

        XCTAssertEqual(compose.handle(.escape), .handled)
        XCTAssertFalse(compose.suggester.isShowing)
        XCTAssertEqual(compose.handle(.escape), .close)

        compose.setTyping("bob", in: .cc)
        await compose.suggester.task?.value
        XCTAssertEqual(compose.handle(.tab), .handled)
        XCTAssertEqual(compose.draft.cc, "bob@example.com, ")
        XCTAssertEqual(compose.handle(.tab), .ignored, "Tab moves focus when there is no list")
        XCTAssertEqual(compose.handle(.up), .ignored)
    }

    /// A burst of typing asks the core once, after the debounce.
    func testSuggestionsAreDebounced() async {
        let service: FakeMailService = makeService()
        let compose: ComposeModel = makeCompose(service, suggestionDebounce: .milliseconds(80))
        compose.setTyping("a", in: .to)
        compose.setTyping("an", in: .to)
        compose.setTyping("ann", in: .to)
        await compose.suggester.task?.value
        XCTAssertEqual(service.suggestionQueries, ["ann"])

        compose.setTyping("", in: .to)
        XCTAssertFalse(compose.suggester.isShowing, "an empty token hides the list at once")
    }

    // MARK: Compose keys and Zen

    /// Key presses map to compose keys.
    func testComposeKeyMapping() {
        XCTAssertEqual(ComposeKey.from(keyCode: 36, characters: "\r", modifiers: [.command]), .send)
        XCTAssertEqual(ComposeKey.from(keyCode: 36, characters: "\r", modifiers: []), .accept)
        XCTAssertEqual(ComposeKey.from(keyCode: 48, characters: "\t", modifiers: []), .tab)
        XCTAssertNil(ComposeKey.from(keyCode: 48, characters: "\t", modifiers: [.shift]))
        XCTAssertEqual(ComposeKey.from(keyCode: 53, characters: "\u{1B}", modifiers: []), .escape)
        XCTAssertEqual(ComposeKey.from(keyCode: 47, characters: ".", modifiers: [.command]), .toggleZen)
        XCTAssertEqual(ComposeKey.from(keyCode: 35, characters: "p", modifiers: [.command]), .togglePreview)
        XCTAssertNil(ComposeKey.from(keyCode: 35, characters: "p", modifiers: [.command, .shift]))
        XCTAssertNil(ComposeKey.from(keyCode: 0, characters: "a", modifiers: []))
    }

    /// A new compose window starts with the preview hidden; `⌘P` (the
    /// Preview button) shows and hides it.
    func testPreviewToggle() {
        let compose: ComposeModel = makeCompose(makeService())
        XCTAssertFalse(compose.showsPreview, "hidden by default")
        XCTAssertEqual(compose.handle(.togglePreview), .handled)
        XCTAssertTrue(compose.showsPreview)
        XCTAssertFalse(compose.isZen)
        XCTAssertEqual(compose.handle(.togglePreview), .handled)
        XCTAssertFalse(compose.showsPreview)
    }

    /// The Preview and Zen buttons are the Ghost button with shortcut: no fill
    /// and text/secondary, or bg/selected and text/primary while on; the
    /// shortcut stays text/secondary. Send is Primary.
    func testComposeButtonStyles() {
        let off: RimuButton.Style = RimuButton.Style(kind: .ghost, isSelected: false)
        XCTAssertEqual(off.fill, Color.clear)
        XCTAssertEqual(off.label, Palette.textSecondary)
        XCTAssertEqual(off.shortcut, Palette.textSecondary)
        let on: RimuButton.Style = RimuButton.Style(kind: .ghost, isSelected: true)
        XCTAssertEqual(on.fill, Palette.selected)
        XCTAssertEqual(on.label, Palette.textPrimary)
        XCTAssertEqual(on.shortcut, Palette.textSecondary)
        let send: RimuButton.Style = RimuButton.Style(kind: .primary, isSelected: false)
        XCTAssertEqual(send.fill, Palette.accentButton)
        XCTAssertEqual(send.label, Palette.textOnAccent)
        XCTAssertEqual(send.shortcut, Palette.textOnAccent)
        XCTAssertEqual(send.opacity, 1)
    }

    /// A disabled Primary button stays readable in every theme: a solid
    /// bg/inset fill with a text/tertiary label, not a dimmed accent with a
    /// text/on-accent label. The quieter kinds are dimmed.
    func testDisabledButtonStyles() {
        let add: RimuButton.Style = RimuButton.Style(kind: .primary, isSelected: false, isEnabled: false)
        XCTAssertEqual(add.fill, Palette.inset)
        XCTAssertEqual(add.label, Palette.textTertiary)
        XCTAssertEqual(add.shortcut, Palette.textTertiary)
        XCTAssertEqual(add.opacity, 1)
        XCTAssertTrue(add.hasBorder, "a disabled Primary button has the border/strong outline")
        XCTAssertFalse(RimuButton.Style(kind: .primary, isSelected: false).hasBorder)
        XCTAssertTrue(RimuButton.Style(kind: .secondary, isSelected: false).hasBorder)
        XCTAssertFalse(RimuButton.Style(kind: .ghost, isSelected: false, isEnabled: false).hasBorder)
        let cancel: RimuButton.Style = RimuButton.Style(kind: .secondary, isSelected: false, isEnabled: false)
        XCTAssertEqual(cancel.fill, Palette.surface)
        XCTAssertEqual(cancel.label, Palette.textPrimary)
        XCTAssertEqual(cancel.opacity, 0.45)
        XCTAssertEqual(RimuButton.Style(kind: .ghost, isSelected: false, isEnabled: false).opacity, 0.45)
        XCTAssertEqual(RimuButton.Style(kind: .secondary, isSelected: false).opacity, 1)
    }

    /// `⌘.` toggles Zen; `⌘P` in Zen leaves it and shows the preview.
    func testZenToggle() async {
        let compose: ComposeModel = makeCompose(makeService())
        XCTAssertFalse(compose.isZen)
        XCTAssertEqual(compose.handle(.toggleZen), .handled)
        XCTAssertTrue(compose.isZen)
        XCTAssertEqual(compose.handle(.togglePreview), .handled)
        XCTAssertFalse(compose.isZen)
        XCTAssertTrue(compose.showsPreview)
        compose.setMarkdown("one two  three\nfour")
        XCTAssertEqual(compose.wordCount, 4)
    }

    // MARK: Attachments

    /// Hostile names stay inside the session directory.
    func testAttachmentFilesStayInTheSession() throws {
        let base: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-att-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let session: AttachmentSession = AttachmentSession(base: base)
        let hostile: [String] = [
            "../../x", "/etc/passwd", "", "a/b/c.pdf", "nul\u{0}byte.txt", "..", ".", "...hidden",
            String(repeating: "é", count: 400) + ".pdf", "C:\\Windows\\evil.exe", "  .  ", "x/../../../y",
        ]
        for name in hostile {
            let url: URL = try session.write(Data("x".utf8), filename: name)
            XCTAssertTrue(AttachmentSession.isInside(url, session.directory), name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), name)
            XCTAssertLessThanOrEqual(AttachmentSession.byteLength(url.lastPathComponent), AttachmentSession.maxNameBytes, name)
            XCTAssertFalse(url.lastPathComponent.hasPrefix("."), name)
            let permissions: Int = try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0
            XCTAssertEqual(permissions & 0o111, 0, "no execute bit for \(name)")
        }
        XCTAssertEqual(AttachmentSession.sanitizedName("../../x"), "_.._x")
        XCTAssertEqual(AttachmentSession.sanitizedName(""), "attachment")
        XCTAssertEqual(AttachmentSession.sanitizedName("a/b"), "a_b")
        XCTAssertEqual(AttachmentSession.sanitizedName("nul\u{0}byte.txt"), "nulbyte.txt")
        XCTAssertTrue(AttachmentSession.sanitizedName(String(repeating: "é", count: 400) + ".pdf").hasSuffix(".pdf"))

        session.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: session.directory.path), "the session is removed on quit")
    }

    /// Types that can run code are save-only; documents are not.
    func testRiskyTypes() {
        let risky: [(String, String)] = [
            ("Setup.app", "application/octet-stream"), ("run.command", "text/plain"), ("x.terminal", ""),
            ("install.pkg", ""), ("disk.dmg", ""), ("script.sh", ""), ("tool.py", ""), ("auto.workflow", ""),
            ("do.shortcut", ""), ("invoice.pdf.app", "application/pdf"), ("Setup.app.", ""), ("x.exe", ""),
            ("page.html", "text/html"), ("noext", "application/x-msdownload"), ("x.scpt", ""), ("p.mobileconfig", ""),
            ("x.jar", ""), ("installer", "application/x-apple-diskimage"), ("JS.JS", ""),
        ]
        for (name, mime) in risky {
            XCTAssertTrue(RiskyFileTypes.isRisky(filename: name, mime: mime), name)
        }
        let safe: [(String, String)] = [
            ("invoice.pdf", "application/pdf"), ("photo.jpg", "image/jpeg"), ("sheet.csv", "text/csv"),
            ("notes.txt", "text/plain"), ("deck.key", ""), ("report.docx", ""), ("archive.zip", "application/zip"),
        ]
        for (name, mime) in safe {
            XCTAssertFalse(RiskyFileTypes.isRisky(filename: name, mime: mime), name)
        }
    }

    /// Preview writes the file and shows it; risky files are refused; Open hands it over.
    func testAttachmentActions() async throws {
        let service: FakeMailService = makeService()
        service.setAttachments(
            [
                AttachmentFile(filename: "../invoice.pdf", mime: "application/pdf", data: Data("%PDF".utf8)),
                AttachmentFile(filename: "Setup.app", mime: "application/octet-stream", data: Data("x".utf8)),
            ],
            for: 1
        )
        let base: URL = FileManager.default.temporaryDirectory.appendingPathComponent("rimu-att-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let session: AttachmentSession = AttachmentSession(base: base)
        let opened: LockedBox<[URL]> = LockedBox([])
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            attachmentSession: session,
            openFile: { url in opened.update { $0.append(url) } }
        )

        let preview: URL? = await model.perform(.preview, messageID: 1, index: 0)
        let url: URL = try XCTUnwrap(preview)
        XCTAssertEqual(model.quickLookURL, url)
        XCTAssertEqual(url.lastPathComponent, "_invoice.pdf")
        XCTAssertTrue(AttachmentSession.isInside(url, session.directory))
        XCTAssertTrue(opened.value.isEmpty, "preview never opens an app")

        let risky: URL? = await model.perform(.open, messageID: 1, index: 1)
        XCTAssertNil(risky)
        XCTAssertEqual(model.notice, RiskyFileTypes.explanation)
        XCTAssertTrue(opened.value.isEmpty)

        await model.perform(.open, messageID: 1, index: 0)
        XCTAssertEqual(opened.value.count, 1)

        let destination: URL = base.appendingPathComponent("saved.app")
        await model.saveAttachment(messageID: 1, index: 1, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data("x".utf8), "risky files can still be saved")
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    // MARK: Traffic lights

    /// Buttons are centred 20 apart at the given centre, in both axis directions.
    func testTrafficLightOrigins() {
        let sizes: [CGSize] = Array(repeating: CGSize(width: 14, height: 16), count: 3)
        let flipped: [CGPoint] = TrafficLights.buttonOrigins(
            buttonSizes: sizes, titlebarHeight: 52, isFlipped: true, firstCentreX: 26, centreY: 26)
        XCTAssertEqual(flipped, [CGPoint(x: 19, y: 18), CGPoint(x: 39, y: 18), CGPoint(x: 59, y: 18)])
        let unflipped: [CGPoint] = TrafficLights.buttonOrigins(
            buttonSizes: sizes, titlebarHeight: 52, isFlipped: false, firstCentreX: 26, centreY: 26)
        XCTAssertEqual(unflipped.map(\.y), [18, 18, 18])
        XCTAssertEqual(TrafficLights.mainWindow().firstCentreX, 26)
        XCTAssertEqual(TrafficLights.composeWindow().firstCentreX, 24)
    }
}
