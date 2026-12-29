import AppKit
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// The "More" menu of a message's sender row: its lines, opening and closing
/// it, its highlight, where it hangs, and what each line does to its message.
@MainActor
final class MessageMenuTests: XCTestCase {
    /// The lines for a conversation, and without the conversation's line for one message.
    func testLines() {
        XCTAssertEqual(
            MessageMenu.entries(messageCount: 3),
            [
                .item(.copyMessage), .item(.copyConversation), .separator, .item(.print), .item(.saveMessage),
                .item(.showHeaders), .item(.showRawMessage),
            ])
        XCTAssertEqual(
            MessageMenu.entries(messageCount: 1),
            [
                .item(.copyMessage), .separator, .item(.print), .item(.saveMessage), .item(.showHeaders),
                .item(.showRawMessage),
            ])
        XCTAssertEqual(
            MessageMenuItem.allCases.map(\.command.title),
            [
                "Copy Message as Markdown", "Copy Conversation as Markdown", "Print…", "Save Message…", "Show Headers",
                "Show Raw Message",
            ])
        XCTAssertEqual(
            MessageMenuItem.allCases.map { $0.command.shortcutLabel(in: .gmail) },
            ["⇧⌘C", "⌥⌘C", "⌘P", "⇧⌘S", "⇧⌘H", "⌥⌘U"])
    }

    /// The button opens the menu on its first line and closes it; one menu
    /// at a time, never with another popover, and none for another conversation.
    func testOpeningAndClosing() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        let reader: ReaderModel = app.model.reader
        XCTAssertNil(reader.messageMenu)
        reader.toggleMessageMenu(for: 1)
        XCTAssertEqual(reader.messageMenu?.messageID, 1)
        XCTAssertEqual(reader.messageMenu?.highlightedItem, .copyMessage)
        XCTAssertTrue(app.model.suspendsWindowShortcuts, "the menu has the keys")
        XCTAssertFalse(app.model.menuAccepts(.archive))
        reader.toggleMessageMenu(for: 2)
        XCTAssertEqual(reader.messageMenu?.messageID, 2, "another message's closes the first")
        reader.toggleMessageMenu(for: 2)
        XCTAssertNil(reader.messageMenu, "a second click closes it")

        let others: [(name: String, toggle: (ReaderModel) -> Void, isOpen: (ReaderModel) -> Bool)] = [
            ("trackers", { $0.toggleTrackers(for: 1) }, { $0.trackersPopover != nil }),
            ("why", { $0.toggleWhy(for: 1) }, { $0.whyPopover != nil }),
            ("signing", { $0.toggleSigning(for: 1) }, { $0.signingPopover != nil }),
            ("encryption", { $0.toggleEncryption(for: 1) }, { $0.encryptionPopover != nil }),
            ("remote content", { $0.toggleRemoteContent(for: 1) }, { $0.remoteContentPopover != nil }),
            ("unsubscribe", { $0.toggleUnsubscribe(for: 1) }, { $0.unsubscribePopover != nil }),
            ("translation", { $0.toggleTranslationMenu(for: 1) }, { $0.translationMenu != nil }),
            ("invite", { $0.toggleInviteMenu(for: 1) }, { $0.inviteMenu != nil }),
        ]
        for other in others {
            reader.toggleMessageMenu(for: 1)
            other.toggle(reader)
            XCTAssertNil(reader.messageMenu, "\(other.name) closes it")
            XCTAssertTrue(other.isOpen(reader), other.name)
            reader.toggleMessageMenu(for: 1)
            XCTAssertFalse(other.isOpen(reader), "it closes \(other.name)")
            reader.closeMessageMenu()
        }

        reader.toggleMessageMenu(for: 1)
        await app.model.open(4)
        XCTAssertNil(reader.messageMenu, "another conversation closes it")
        reader.toggleMessageMenu(for: 4)
        reader.clear()
        XCTAssertNil(reader.messageMenu)
    }

    /// Collapsing the menu's message closes it; another message's collapse does not.
    func testCollapsingTheMessageClosesIt() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        let reader: ReaderModel = app.model.reader
        for id: UInt64 in [2, 3] {
            await reader.toggle(id)
        }
        XCTAssertEqual(reader.state.messages.map(\.isExpanded), [true, true, true])
        reader.toggleMessageMenu(for: 2)
        await reader.toggle(3)
        XCTAssertEqual(reader.messageMenu?.messageID, 2)
        await reader.toggle(2)
        XCTAssertNil(reader.messageMenu)
    }

    /// The line for the conversation comes and goes with its other messages;
    /// a menu whose highlighted line goes closes.
    func testLinesFollowTheConversation() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        let reader: ReaderModel = app.model.reader
        func regroup(_ ids: [UInt64], threadId: Int64) async throws {
            app.service.setThread(ids, threadId: threadId)
            _ = await reader.reloadThread(row: try XCTUnwrap(reader.state.row), movedFrom: nil, isSeen: { true })
        }
        reader.toggleMessageMenu(for: 1)
        reader.moveMessageMenuHighlight(by: 1)
        reader.moveMessageMenuHighlight(by: 1)
        XCTAssertEqual(reader.messageMenu?.highlightedItem, .print)
        try await regroup([2, 3], threadId: 200)
        XCTAssertEqual(reader.messageMenu?.entries, MessageMenu.entries(messageCount: 1))
        XCTAssertEqual(reader.messageMenu?.highlightedItem, .print, "the highlight stays on its line")
        try await regroup([2, 3], threadId: 100)
        XCTAssertEqual(reader.messageMenu?.entries, MessageMenu.entries(messageCount: 3))
        reader.highlightMessageMenu(1)
        XCTAssertEqual(reader.messageMenu?.highlightedItem, .copyConversation)
        try await regroup([2, 3], threadId: 200)
        XCTAssertNil(reader.messageMenu)
    }

    /// Once the conversation has no messages any more, those shown are from
    /// before: the menu does not offer to copy all of it, open or opened again.
    func testAnEmptiedConversationIsNotOffered() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        let reader: ReaderModel = app.model.reader
        let row: MessageRow = try XCTUnwrap(reader.state.row)
        func reload(threadId: Int64) async {
            app.service.setThread([1, 2, 3], threadId: threadId)
            _ = await reader.reloadThread(row: row, movedFrom: nil, isSeen: { true })
        }
        reader.toggleMessageMenu(for: 1)
        XCTAssertEqual(reader.messageMenu?.entries, MessageMenu.entries(messageCount: 3))
        await reload(threadId: 200)
        XCTAssertEqual(reader.state.messages.count, 3, "they stay readable")
        XCTAssertFalse(app.model.menuEnables(.copyConversationMarkdown))
        XCTAssertEqual(reader.messageMenu?.entries, MessageMenu.entries(messageCount: 1))
        XCTAssertEqual(reader.messageMenu?.highlightedItem, .copyMessage)
        reader.closeMessageMenu()
        reader.toggleMessageMenu(for: 1)
        XCTAssertEqual(reader.messageMenu?.entries, MessageMenu.entries(messageCount: 1))
        await reload(threadId: 100)
        XCTAssertEqual(reader.messageMenu?.entries, MessageMenu.entries(messageCount: 3))
        reader.highlightMessageMenu(1)
        await reload(threadId: 200)
        XCTAssertNil(reader.messageMenu, "its highlighted line went")
    }

    /// The command palette takes the keys: the menu under it closes.
    func testThePaletteClosesTheMenu() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        app.model.reader.toggleMessageMenu(for: 1)
        await app.model.startFromMenu(.openCommandPalette)?.value
        XCTAssertTrue(app.model.palette.isOpen)
        XCTAssertNil(app.model.reader.messageMenu)
        app.model.palette.close()
        await app.model.openInNewTab(5)
        let tab: MailTab = try XCTUnwrap(app.model.tabs.active)
        tab.reader.toggleMessageMenu(for: 5)
        app.model.openPalette()
        XCTAssertNil(tab.reader.messageMenu)
    }

    /// The arrows step over the separator and stop at the ends; the pointer never highlights it.
    func testHighlight() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        let reader: ReaderModel = app.model.reader
        reader.toggleMessageMenu(for: 1)
        reader.moveMessageMenuHighlight(by: -1)
        XCTAssertEqual(reader.messageMenu?.highlightedItem, .copyMessage)
        var passed: [MessageMenuItem?] = []
        for _ in 0..<6 {
            reader.moveMessageMenuHighlight(by: 1)
            passed.append(reader.messageMenu?.highlightedItem)
        }
        XCTAssertEqual(
            passed, [.copyConversation, .print, .saveMessage, .showHeaders, .showRawMessage, .showRawMessage])
        reader.highlightMessageMenu(2)
        XCTAssertEqual(reader.messageMenu?.highlightedItem, .showRawMessage, "2 is the separator")
        reader.highlightMessageMenu(3)
        XCTAssertEqual(reader.messageMenu?.highlightedItem, .print)
        reader.moveMessageMenuHighlight(by: -1)
        XCTAssertEqual(reader.messageMenu?.highlightedItem, .copyConversation)
    }

    /// Every line acts on the menu's message, though a reply would answer
    /// another, and closes the menu.
    func testEveryLineActsOnItsMessage() async throws {
        for item in MessageMenuItem.allCases {
            let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
            let reader: ReaderModel = app.model.reader
            XCTAssertEqual(reader.replyTargetID, 1)
            reader.toggleMessageMenu(for: 2)
            let task: Task<Void, Never> = app.model.startMessageMenu(item, in: reader)
            XCTAssertNil(reader.messageMenu, "\(item)")
            // Another conversation opened meanwhile changes nothing.
            let click: Task<Void, Never> = app.model.startClick(4, .activate)
            await task.value
            await click.value
            switch item {
            case .copyMessage:
                XCTAssertEqual(app.scopes, [.message(messageId: 2)])
                XCTAssertEqual(app.service.copiedMarkdownStore.calls.first?.messages.map(\.messageId), [3, 2, 1])
            case .copyConversation:
                XCTAssertEqual(app.scopes, [.conversation(subject: "Subject 1")])
            case .print:
                XCTAssertEqual(app.desk.printed, [[2]])
            case .saveMessage:
                XCTAssertEqual(app.desk.saved.count, 1)
                XCTAssertEqual(app.desk.saved.first?.contains("Subject 2"), true, "\(app.desk.saved)")
            case .showHeaders:
                XCTAssertEqual(app.model.sources.windows.map(\.messageID), [2])
                XCTAssertEqual(app.model.sources.windows.map(\.view), [.headers])
            case .showRawMessage:
                XCTAssertEqual(app.model.sources.windows.map(\.messageID), [2])
                XCTAssertEqual(app.model.sources.windows.map(\.view), [.raw])
            }
        }
    }

    /// A line the menu does not have does nothing, and neither does one with no menu open.
    func testOnlyShownLinesRun() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self, open: 4)
        await app.model.startMessageMenu(.copyMessage, in: app.model.reader).value
        app.model.reader.toggleMessageMenu(for: 4)
        await app.model.startMessageMenu(.copyConversation, in: app.model.reader).value
        XCTAssertEqual(app.scopes, [])
        XCTAssertEqual(app.model.reader.messageMenu?.messageID, 4)
    }

    /// In a message window and in a mail tab the open menu has that window's keys.
    func testWindowsAndTabs() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self, open: 4)
        await app.model.openInWindow(1)
        let window: MailTab = try XCTUnwrap(app.model.messageWindows.windows.first)
        app.model.messageWindows.focus(window.id)
        XCTAssertFalse(app.model.suspendsShortcuts(in: .message(window.id)))
        window.reader.toggleMessageMenu(for: 3)
        XCTAssertTrue(app.model.suspendsShortcuts(in: .message(window.id)))
        XCTAssertFalse(app.model.menuAccepts(.archive))
        XCTAssertFalse(app.model.suspendsWindowShortcuts, "the main window keeps its own")
        await app.model.startMessageMenu(.copyMessage, in: window.reader).value
        XCTAssertEqual(app.copied, "message 3")
        XCTAssertFalse(app.model.suspendsShortcuts(in: .message(window.id)))
        app.model.messageWindows.blur(window.id)

        await app.model.openInNewTab(5)
        let tab: MailTab = try XCTUnwrap(app.model.tabs.active)
        tab.reader.toggleMessageMenu(for: 5)
        XCTAssertTrue(app.model.suspendsWindowShortcuts)
        await app.model.startMessageMenu(.copyMessage, in: tab.reader).value
        XCTAssertEqual(app.copied, "message 5")
        XCTAssertFalse(app.model.suspendsWindowShortcuts)
    }

    /// In the pane the card is 292 wide, 4 under its button and ends where
    /// the button ends; the button says that its menu is open.
    func testWhereTheMenuHangs() async throws {
        let app: CopyMarkdownApp = await CopyMarkdownApp.make(for: self)
        let size: CGSize = CGSize(width: 860, height: 900)
        let view: NSView = NSHostingView(
            rootView: ReadingPaneView(model: app.model, reader: app.model.reader)
                .frame(width: size.width, height: size.height))
        func frame(_ label: String, in elements: [NSObject]) throws -> CGRect {
            let element: NSObject = try XCTUnwrap(elements.first { $0.spokenLabel == label }, "no \(label)")
            return (element as AnyObject).accessibilityFrame()
        }
        // Taken before: VoiceOver has only the menu while it is open. Only
        // the last message is expanded, so there is one button.
        let closed: [NSObject] = try await HostedAccessibility.open(view, size: size, in: self)
        let button: CGRect = try frame("More", in: closed)
        app.model.reader.toggleMessageMenu(for: 1)
        let title: String = "Copy Message as Markdown"
        try await QuickReplyFixtures.waitUntil {
            HostedAccessibility.elements(under: view).contains { $0.spokenLabel == title }
        }
        // Screen coordinates grow upwards.
        let line: CGRect = try frame(title, in: HostedAccessibility.elements(under: view))
        let inset: CGFloat = RowMenu.padding
        XCTAssertEqual(line.width + 2 * inset, 292, accuracy: 0.6)
        XCTAssertEqual(line.maxX + inset, button.maxX, accuracy: 0.6)
        XCTAssertEqual(button.minY - (line.maxY + inset), 4, accuracy: 0.6)
    }
}
