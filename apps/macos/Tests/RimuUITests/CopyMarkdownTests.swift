import AppKit
import RimuCore
import XCTest

@testable import RimuUI

/// "Copy Message as Markdown" and "Copy Conversation as Markdown": where the
/// commands are, what they ask the core for, what reaches the clipboard and
/// what the toasts say.
@MainActor
final class CopyMarkdownTests: XCTestCase {
    /// The two commands.
    private let commands: [MailCommand] = [.copyMessageMarkdown, .copyConversationMarkdown]

    // MARK: Where they are

    /// Titles, icon and keys; the keys belong to them alone in every preset.
    func testTitlesIconAndKeys() throws {
        XCTAssertEqual(commands.map(\.title), ["Copy Message as Markdown", "Copy Conversation as Markdown"])
        XCTAssertEqual(commands.map(\.icon), [.markdown, .markdown])
        XCTAssertEqual(commands.map(\.repeatsWhileHeld), [false, false])
        let chords: [KeyChord] = [
            try XCTUnwrap(KeyChord(characters: "c", flags: [.shift, .command])),
            try XCTUnwrap(KeyChord(characters: "c", flags: [.option, .command])),
        ]
        for preset in KeymapPreset.allCases {
            XCTAssertEqual(commands.map { $0.shortcutLabel(in: preset) }, ["⇧⌘C", "⌥⌘C"], "\(preset)")
            for (command, chord) in zip(commands, chords) {
                XCTAssertEqual(Keymap.command(for: chord, in: preset), command, "\(preset)")
                let owners: [MailCommand] = MailCommand.allCases.filter {
                    Keymap.chords(for: $0, in: preset).contains(chord)
                }
                XCTAssertEqual(owners, [command], "\(preset)")
            }
            let copy: KeyChord = try XCTUnwrap(KeyChord(characters: "c", flags: [.command]))
            XCTAssertNil(Keymap.command(for: copy, in: preset), "⌘C copies the selected text")
        }
    }

    /// One row in Settings › Shortcuts, in every preset, true to the keys.
    func testShortcutTable() throws {
        for preset in KeymapPreset.allCases {
            let rows: [ShortcutRow] = ShortcutTable.groups(for: preset).flatMap(\.rows).filter {
                $0.label == "Copy message / conversation as Markdown"
            }
            XCTAssertEqual(rows.count, 1, "\(preset)")
            let row: ShortcutRow = try XCTUnwrap(rows.first)
            XCTAssertEqual(row.keys.count, 2, "\(preset)")
            XCTAssertTrue(ShortcutTable.isBound(row), "\(preset)")
        }
    }

    /// The palette lists both with their keys, and why they cannot run.
    func testPaletteAndReasons() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self, open: nil)
        func entries() -> [PaletteEntry] {
            app.model.paletteEntries().filter { commands.map(PaletteAction.command).contains($0.action) }
        }
        XCTAssertEqual(entries().map(\.title), commands.map(\.title))
        XCTAssertEqual(entries().map(\.shortcut), ["⇧⌘C", "⌥⌘C"])
        XCTAssertEqual(entries().map(\.disabledReason), ["Open a message first", "Open a message first"])
        await app.model.open(1)
        XCTAssertEqual(entries().map(\.disabledReason), [nil, nil])
        await app.model.perform(.selectAll)
        XCTAssertEqual(
            entries().map(\.disabledReason), ["Not for several conversations", "Not for several conversations"])
        for command in commands {
            await app.model.perform(command)
        }
        XCTAssertEqual(app.scopes, [], "nothing is copied for several conversations")
        XCTAssertEqual(app.copied, "before")
    }

    // MARK: What is asked for

    /// The date as the text names it, whatever the Mac's own format is.
    func testDates() throws {
        let copenhagen: TimeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Copenhagen"))
        let tokyo: TimeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        XCTAssertEqual(MarkdownCopyText.date(1_795_800_000, timeZone: copenhagen), "27 November 2026, 18:20")
        XCTAssertEqual(MarkdownCopyText.date(1_795_800_000, timeZone: tokyo), "28 November 2026, 02:20")
        XCTAssertEqual(MarkdownCopyText.date(1_793_494_800, timeZone: copenhagen), "1 November 2026, 02:00")
        XCTAssertEqual(MarkdownCopyText.date(nil), "")
    }

    /// The key copies the message a reply would answer, and nothing of the others.
    func testTheKeyCopiesTheMessageAReplyWouldAnswer() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        await app.model.perform(.copyMessageMarkdown)
        XCTAssertEqual(app.scopes, [.message(messageId: 1)])
        XCTAssertEqual(app.copied, "message 1")
        await app.model.perform(.previousInThread)
        XCTAssertEqual(app.model.reader.replyTargetID, 2)
        await app.model.perform(.copyMessageMarkdown)
        XCTAssertEqual(app.scopes.last, .message(messageId: 2))
        let expected: [[MarkdownMessage]] = [1, 2].map { id in
            [
                MarkdownMessage(
                    messageId: id, date: MarkdownCopyText.date(FakeMailService.row(id: id, read: true).date),
                    translation: nil, layout: .asSent, allowRemote: false, terms: [], quotes: .open(places: []))
            ]
        }
        XCTAssertEqual(app.service.copiedMarkdownStore.calls.map(\.messages), expected)
        XCTAssertEqual(app.service.copiedMarkdownStore.mainThreadCalls, 0)
        XCTAssertEqual(app.toast, "Message copied as Markdown")
    }

    // MARK: What is open on screen

    /// A mail with a quoted message and another one inside it.
    private static let withQuotes: String = {
        let open: (Int) -> String = { "\(QuoteFolding.openPrefix)\($0)\(QuoteFolding.closedSuffix)</summary>" }
        return "<p>new</p>\(open(1))<p>one</p>\(open(2))<p>two</p></details></details>"
    }()

    /// The quotes said to be open in the last copy, message by message.
    ///
    /// - Parameter app: The app.
    /// - Returns: The quotes, oldest message first.
    private func quotes(_ app: CopyMarkdownApp) -> [MarkdownQuotes] {
        app.service.copiedMarkdownStore.calls.last?.messages.map(\.quotes) ?? []
    }

    /// The quotes the setting opens are copied, in messages that are not
    /// expanded too, and so are those opened by hand.
    func testQuotesOpenOnScreenAreTold() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self, open: nil)
        app.service.setDocument(Self.withQuotes, for: 1)
        await app.model.open(1)
        await app.model.perform(.copyConversationMarkdown)
        XCTAssertEqual(quotes(app), [.levels(count: 0), .levels(count: 0), .open(places: [])])

        app.model.reader.noteOpenQuotes([0, 1], in: 1)
        for command in commands {
            await app.model.perform(command)
            XCTAssertEqual(quotes(app).last, .open(places: [0, 1]), "opened by hand")
        }
        app.model.reader.noteOpenQuotes([], in: 1)
        await app.model.perform(.copyMessageMarkdown)
        XCTAssertEqual(quotes(app), [.open(places: [])], "closed again")

        for (shown, places) in [(ShownQuotes.one, [0]), (.two, [0, 1]), (.all, [0, 1])] as [(ShownQuotes, [UInt32])] {
            app.model.reader.noteOpenQuotes(nil, in: 1)
            app.model.general.shownQuotes = shown
            await app.model.reader.renderAgain(1)
            await app.model.perform(.copyConversationMarkdown)
            let folded: MarkdownQuotes = .levels(count: shown.levels)
            XCTAssertEqual(quotes(app), [folded, folded, .open(places: places)], "\(shown)")
        }
    }

    /// The core is told what else decides what is folded.
    func testHowAMessageIsShownIsTold() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        app.model.simplified.toggle(1)
        app.model.simplified.toggle(2)
        await app.model.reader.renderAgain(1)
        await app.model.perform(.copyConversationMarkdown)
        let messages: [MarkdownMessage] = try XCTUnwrap(app.service.copiedMarkdownStore.calls.last?.messages)
        XCTAssertEqual(messages.map(\.layout), [.asSent, .simplified, .simplified])
        XCTAssertEqual(messages.map(\.allowRemote), [false, false, false])
    }

    /// The conversation goes with the subject shown above it.
    func testTheConversationIsCopiedWithItsSubject() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        await app.model.perform(.copyConversationMarkdown)
        XCTAssertEqual(app.scopes, [.conversation(subject: "Subject 1")])
        XCTAssertEqual(app.service.copiedMarkdownStore.calls.first?.messages.map(\.messageId), [3, 2, 1])
        XCTAssertEqual(app.copied, "conversation 3, 2, 1: Subject 1")
        XCTAssertEqual(app.toast, "3 messages copied as Markdown")
    }

    /// A conversation of one message is copied as that message.
    func testAConversationOfOneMessageIsAMessage() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self, open: 4)
        await app.model.perform(.copyConversationMarkdown)
        XCTAssertEqual(app.scopes, [.message(messageId: 4)])
        XCTAssertEqual(app.toast, "Message copied as Markdown")
    }

    /// A message shown translated is copied so, with the language it was
    /// translated into, and with the translated subject while that is shown.
    func testShownTranslationsAreTold() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self, open: nil)
        app.service.languagesByMessage = [1: "ru", 2: "ru"]
        app.service.installedTranslationModels = ["ru-en": 1]
        await app.model.open(1)
        let target: String = app.model.translation.settings.targetLanguage
        XCTAssertEqual(target, "en", "the fixture's models lead there")
        try await app.model.reader.translate(1)
        await app.model.perform(.copyConversationMarkdown)
        let first: FakeCopiedMarkdownStore.Call = try XCTUnwrap(app.service.copiedMarkdownStore.calls.last)
        XCTAssertEqual(
            first.messages.map(\.translation),
            [nil, nil, MarkdownTranslation(from: "ru", to: "en", languageName: "Russian")],
            "2 could be translated and is shown as it was written")
        XCTAssertEqual(
            first.scope, .conversation(subject: app.model.subjectInPlaceOfRow(in: app.model.reader) ?? "Subject 1"))
        await app.model.reader.showOriginal(1)
        await app.model.perform(.copyConversationMarkdown)
        let second: FakeCopiedMarkdownStore.Call = try XCTUnwrap(app.service.copiedMarkdownStore.calls.last)
        XCTAssertEqual(second.messages.map(\.translation), [nil, nil, nil])
        XCTAssertEqual(second.scope, .conversation(subject: "Subject 1"))
    }

    // MARK: The clipboard

    /// The clipboard gets the text as plain text and nothing else.
    func testTheClipboardHoldsPlainTextOnly() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        await app.model.perform(.copyMessageMarkdown)
        XCTAssertEqual(app.copied, "message 1")
        XCTAssertNil(app.pasteboard.string(forType: .html), "what was there is gone")
        XCTAssertNil(app.pasteboard.data(forType: .rtf))
        XCTAssertEqual(app.pasteboard.pasteboardItems?.count, 1)
    }

    /// A failure leaves the clipboard alone and says so; the next copy works.
    func testAFailureLeavesTheClipboard() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        for command in commands {
            app.service.copiedMarkdownStore.setFailure(.NotFound(message: "gone"))
            await app.model.perform(command)
            XCTAssertEqual(app.copied, "before")
            XCTAssertEqual(app.pasteboard.string(forType: .html), "<b>before</b>")
            XCTAssertEqual(app.model.errorToast, .folderFailed("Could not copy the message"))
            XCTAssertNil(app.model.undo.offer)
        }
        app.service.copiedMarkdownStore.setFailure(nil)
        await app.model.perform(.copyMessageMarkdown)
        XCTAssertEqual(app.copied, "message 1")
        XCTAssertNil(app.model.errorToast, "the toast of the copy replaces it")
    }

    /// Of two copies under way the one asked for last is on the clipboard,
    /// also when the first is ready after it.
    func testTheLastCopyWins() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        let open: OpenTarget = try XCTUnwrap(app.model.openTarget)
        let held: HeldCall = HeldCall()
        app.service.copiedMarkdownStore.hold(held)
        let slow: Task<Void, Never> = Task { await app.model.copyMarkdown(.conversation, of: open) }
        try await QuickReplyFixtures.waitUntil { held.isWaiting }
        await app.model.copyMarkdown(.message, of: open)
        XCTAssertEqual(app.copied, "message 1")
        held.release()
        await slow.value
        XCTAssertEqual(app.scopes.count, 2)
        XCTAssertEqual(app.copied, "message 1", "the first one came too late")
        XCTAssertEqual(app.toast, "Message copied as Markdown")
    }

    /// What was copied by hand while the text was made stays, and no toast says otherwise.
    func testANewerCopyByHandStays() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        let held: HeldCall = HeldCall()
        app.service.copiedMarkdownStore.hold(held)
        let slow: Task<Void, Never> = Task { await app.model.perform(.copyConversationMarkdown) }
        try await QuickReplyFixtures.waitUntil { held.isWaiting }
        XCTAssertTrue(PlainTextPasteboard.write("newer selection", to: app.pasteboard))
        held.release()
        await slow.value
        XCTAssertEqual(app.copied, "newer selection")
        XCTAssertNil(app.toast)
        XCTAssertNil(app.model.errorToast)
    }

    /// What was copied by hand while the command waited for its conversation stays as well.
    func testANewerCopyWhileTheConversationLoadsStays() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self, open: nil)
        let held: HeldCall = HeldCall()
        app.service.threadMessagesHook = { held.wait() }
        let opening: Task<Void, Never> = Task { await app.model.openChild(row: 1, message: 2) }
        try await QuickReplyFixtures.waitUntil { held.isWaiting }
        let copying: Task<Void, Never> = try XCTUnwrap(app.model.startFromMenu(.copyConversationMarkdown))
        XCTAssertTrue(PlainTextPasteboard.write("newer selection", to: app.pasteboard))
        held.release()
        await opening.value
        await copying.value
        XCTAssertEqual(app.copied, "newer selection")
        XCTAssertNil(app.toast)
        XCTAssertNil(app.model.errorToast)
    }

    /// A copy that ends while the next one waits for its conversation is not
    /// taken for one made by hand: both reach the clipboard, the last one stays.
    func testACopyWaitsThroughTheOneBefore() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self, open: 4)
        let making: HeldCall = HeldCall()
        app.service.copiedMarkdownStore.hold(making)
        let first: Task<Void, Never> = Task { await app.model.perform(.copyMessageMarkdown) }
        try await QuickReplyFixtures.waitUntil { making.isWaiting }
        let loading: HeldCall = HeldCall()
        app.service.threadMessagesHook = { loading.wait() }
        let opening: Task<Void, Never> = Task { await app.model.openChild(row: 1, message: 2) }
        try await QuickReplyFixtures.waitUntil { loading.isWaiting }
        let second: Task<Void, Never> = try XCTUnwrap(app.model.startFromMenu(.copyConversationMarkdown))
        making.release()
        await first.value
        XCTAssertEqual(app.copied, "message 4")
        loading.release()
        await opening.value
        await second.value
        XCTAssertEqual(app.copied, "conversation 3, 2, 1: Subject 1")
        XCTAssertEqual(app.toast, "3 messages copied as Markdown")
    }

    /// A copy that cannot be made still replaces the one before, whose text
    /// comes too late to follow the notice.
    func testACopyThatFailsDropsTheOneBefore() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self, open: 4)
        let held: HeldCall = HeldCall()
        app.service.copiedMarkdownStore.hold(held)
        let slow: Task<Void, Never> = Task { await app.model.perform(.copyMessageMarkdown) }
        try await QuickReplyFixtures.waitUntil { held.isWaiting }
        app.service.threadMessagesHook = { throw RimuError.Storage(message: "busy") }
        await app.model.openChild(row: 1, message: 2)
        await app.model.perform(.copyMessageMarkdown)
        XCTAssertEqual(app.model.errorToast, .folderFailed("Could not copy the message"))
        held.release()
        await slow.value
        XCTAssertEqual(app.copied, "before")
        XCTAssertNil(app.toast)
        XCTAssertEqual(app.model.errorToast, .folderFailed("Could not copy the message"))
    }

    /// While the conversation could not be read, nothing else is copied in its place.
    func testAConversationThatCouldNotBeReadIsNotCopied() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self, open: nil)
        app.service.threadMessagesHook = { throw RimuError.Storage(message: "busy") }
        await app.model.openChild(row: 1, message: 2)
        for command in commands {
            await app.model.perform(command)
            XCTAssertEqual(app.model.errorToast, .folderFailed("Could not copy the message"))
        }
        await app.model.open(4)
        await app.model.open(1)
        await app.model.perform(.copyConversationMarkdown)
        XCTAssertEqual(app.scopes, [])
        XCTAssertEqual(app.copied, "before")
        XCTAssertNil(app.toast)
        await app.model.perform(.copyMessageMarkdown)
        XCTAssertEqual(app.copied, "message 1", "the message that is shown")

        app.service.threadMessagesHook = nil
        await app.model.openChild(row: 1, message: 2)
        await app.model.perform(.copyMessageMarkdown)
        XCTAssertEqual(app.copied, "message 2")
        await app.model.perform(.copyConversationMarkdown)
        XCTAssertEqual(app.copied, "conversation 3, 2, 1: Subject 1")
    }

    // MARK: The toasts

    /// Every text, word for word as drawn.
    func testToastTexts() {
        func text(_ messages: UInt32, encrypted: UInt32, scope: MarkdownScope) -> String {
            MarkdownCopyText.done(
                CopiedMarkdown(markdown: "", messages: messages, encrypted: encrypted), scope: scope)
        }
        let conversation: MarkdownScope = .conversation(subject: "Plan")
        XCTAssertEqual(text(1, encrypted: 0, scope: .message(messageId: 1)), "Message copied as Markdown")
        XCTAssertEqual(
            text(1, encrypted: 1, scope: .message(messageId: 1)), "Only the header copied, the message is encrypted")
        XCTAssertEqual(text(5, encrypted: 0, scope: conversation), "5 messages copied as Markdown")
        XCTAssertEqual(text(5, encrypted: 1, scope: conversation), "4 of 5 messages copied, 1 is encrypted")
        XCTAssertEqual(text(5, encrypted: 2, scope: conversation), "3 of 5 messages copied, 2 are encrypted")
    }

    /// The toast has a check and no action, and leaves nothing to undo.
    func testTheToastOffersNothing() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        app.service.copiedMarkdownStore.setEncrypted(1)
        await app.model.perform(.copyConversationMarkdown)
        let offer: UndoOffer = try XCTUnwrap(app.model.undo.offer)
        XCTAssertEqual(offer.label, "2 of 3 messages copied, 1 is encrypted")
        XCTAssertFalse(UndoToastStyle.offersUndo(offer))
        XCTAssertNil(UndoToastStyle.savedFiles(offer))
        XCTAssertNil(app.model.undo.newest, "nothing to undo with z")
    }

    // MARK: Other places

    /// In a message window and in a mail tab the keys are about the conversation there.
    func testWindowsAndTabs() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self, open: 4)
        await app.model.openInWindow(1)
        let window: MailTab = try XCTUnwrap(app.model.messageWindows.windows.first)
        app.model.messageWindows.focus(window.id)
        await app.model.perform(.copyConversationMarkdown)
        XCTAssertEqual(app.copied, "conversation 3, 2, 1: Subject 1")
        app.model.messageWindows.blur(window.id)
        await app.model.openInNewTab(5)
        await app.model.perform(.copyMessageMarkdown)
        XCTAssertEqual(app.copied, "message 5")
        app.model.tabs.selectMailbox()
        await app.model.perform(.copyMessageMarkdown)
        XCTAssertEqual(app.copied, "message 4")
    }

    /// A source window has nothing to copy as Markdown, and the mail behind it is not meant.
    func testNothingIsCopiedFromASourceWindow() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self, open: 4)
        await app.model.perform(.showRawMessage)
        let window: MessageSourceModel = try XCTUnwrap(app.model.sources.windows.first)
        await app.model.open(1)
        app.model.sources.focus(window.id)
        for command in commands {
            XCTAssertFalse(app.model.menuAccepts(command))
            await app.model.perform(command)
        }
        XCTAssertEqual(app.scopes, [])
        XCTAssertEqual(app.copied, "before")
        app.model.sources.blur(window.id)
        for command in commands {
            XCTAssertTrue(app.model.menuAccepts(command))
        }
        await app.model.perform(.copyMessageMarkdown)
        XCTAssertEqual(app.copied, "message 1")
    }

    /// A message opened from a file is copied like any other.
    func testMessageFiles() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self, open: nil)
        let file: URL = FileManager.default.temporaryDirectory.appendingPathComponent("copy-\(UUID().uuidString).eml")
        try Data("From: a@example.com\r\nSubject: A\r\n\r\nA\r\n".utf8).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        await app.model.openMessageFile(file)
        let window: MailTab = try XCTUnwrap(app.model.messageWindows.windows.first)
        let id: UInt64 = try XCTUnwrap(window.reader.state.row?.id)
        app.model.messageWindows.focus(window.id)
        for command in commands {
            XCTAssertNil(app.model.unavailableReason(command))
            await app.model.perform(command)
            XCTAssertEqual(app.scopes.last, .message(messageId: id))
        }
        XCTAssertEqual(app.copied, "message \(id)")
    }
}
