import AppKit
import RimuCore
import XCTest

@testable import RimuUI

/// An app for the tests of "Copy as Markdown", with a clipboard of its own.
@MainActor
struct CopyMarkdownApp {
    /// The fake core.
    let service: FakeMailService
    /// The app.
    let model: AppModel
    /// The clipboard it copies to; never the Mac's.
    let pasteboard: NSPasteboard
    /// What prints and asks where to save.
    let desk: RecordingDesk

    /// An account with messages 1…5 in its inbox (10): 1, 2 and 3 are one
    /// conversation (3 the oldest), 4 and 5 stand alone. The clipboard holds
    /// "before", as text and as HTML.
    ///
    /// - Parameters:
    ///   - test: The test, which gives the clipboard back when it ends.
    ///   - open: The message to open, if any.
    ///   - preferences: The stored preferences.
    /// - Returns: The app.
    static func make(
        for test: XCTestCase, open: UInt64? = 1, preferences: MemoryPreferences = MemoryPreferences()
    ) async -> CopyMarkdownApp {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3, 4, 5], to: 10, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        for id: UInt64 in 1...5 {
            CommandOrderFixtures.makePrintable(id, in: service)
        }
        let pasteboard: NSPasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        pasteboard.setString("before", forType: .string)
        pasteboard.setString("<b>before</b>", forType: .html)
        test.addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        let desk: RecordingDesk = RecordingDesk()
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero, undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: preferences, dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, printer: desk, savePanel: desk, folderPanel: desk,
                copyText: { PlainTextPasteboard.write($0, to: pasteboard) },
                clipboardChanges: { pasteboard.changeCount }))
        await model.loadInitialState()
        await model.selectMailbox(10)
        if let open {
            await model.open(open)
        }
        return CopyMarkdownApp(service: service, model: model, pasteboard: pasteboard, desk: desk)
    }

    /// The text on the clipboard.
    var copied: String? {
        pasteboard.string(forType: .string)
    }

    /// What was asked to be copied, call by call.
    var scopes: [MarkdownScope] {
        service.copiedMarkdownStore.calls.map(\.scope)
    }

    /// The text of the toast that says something was done.
    var toast: String? {
        model.undo.offer?.label
    }
}
