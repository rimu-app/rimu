import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// An account's signature choices: which kinds of mail are signed, where the
/// signature goes in a reply or forward, and how Settings › Accounts stores them.
@MainActor
final class SignatureOptionsTests: XCTestCase {
    /// Every kind signed, right after the text: what an account starts with.
    private static let standard: SignatureChoices = SignatureChoices(
        onNew: true, onReplies: true, onForwards: true, position: .afterText)

    /// An account with the signature "Gleb".
    ///
    /// - Parameters:
    ///   - choices: Its signature choices.
    ///   - signature: Its signature.
    /// - Returns: The account.
    private func account(_ choices: SignatureChoices, signature: String = "Gleb") -> AccountInfo {
        AccountInfo(
            id: 1, email: "me@example.com", username: "me@example.com", displayName: "", signature: signature,
            signatureOnNew: choices.onNew, signatureOnReplies: choices.onReplies, signatureOnForwards: choices.onForwards,
            signatureAtEnd: choices.position == .atEnd, canSync: true, auth: .password, usesLabels: false, addresses: [])
    }

    /// Choices that differ from the standard ones.
    ///
    /// - Parameter change: Edits the standard choices.
    /// - Returns: The choices.
    private func choices(_ change: (inout SignatureEdit) -> Void) -> SignatureChoices {
        var edit: SignatureEdit = SignatureEdit()
        change(&edit)
        return edit.applied(to: Self.standard)
    }

    // MARK: What the editor writes

    /// An account read without the new fields signs everything after the text.
    func testAccountsStartSigningEverythingAfterTheText() {
        let plain: AccountInfo = AccountInfo(
            id: 1, email: "me@example.com", username: "me@example.com", displayName: "", signature: "Gleb", canSync: true,
            auth: .password, usesLabels: false, addresses: [])
        XCTAssertEqual(plain.signatureChoices, Self.standard)
        for kind in DraftKind.allCases {
            XCTAssertTrue(plain.signs(kind))
            XCTAssertEqual(plain.draftSignature(for: kind), DraftSignature(text: "Gleb", position: .afterText))
        }
    }

    /// Each checkbox decides its own kind of mail; a blank signature signs nothing.
    func testEachSwitchDecidesItsKind() {
        for off in DraftKind.allCases {
            let account: AccountInfo = account(choices { $0.set(false, for: off) })
            for kind in DraftKind.allCases {
                XCTAssertEqual(account.signs(kind), kind != off, "\(off) off, \(kind)")
                XCTAssertEqual(account.draftSignature(for: kind).text, kind == off ? "" : "Gleb")
            }
            XCTAssertEqual(account.signatureChoices.isOn(off), false)
        }
        let blank: AccountInfo = account(Self.standard, signature: " \n")
        XCTAssertEqual(DraftKind.allCases.map(blank.signs), [false, false, false])
    }

    /// At the very end: a reply's signature follows the quote; a forward's is
    /// not written into the draft at all (the core adds it after the original).
    func testThePlaceDecidesWhereTheEditorWritesIt() {
        let atEnd: AccountInfo = account(choices { $0.position = .atEnd })
        XCTAssertEqual(atEnd.draftSignature(for: .new), DraftSignature(text: "Gleb", position: .atEnd))
        XCTAssertEqual(atEnd.draftSignature(for: .reply), DraftSignature(text: "Gleb", position: .atEnd))
        XCTAssertEqual(atEnd.draftSignature(for: .forward), DraftSignature(text: "", position: .atEnd))
        XCTAssertTrue(atEnd.signs(.forward), "it is still signed, on send")

        let after: DraftSignature = DraftSignature(text: "Gleb", position: .afterText)
        let end: DraftSignature = DraftSignature(text: "Gleb", position: .atEnd)
        XCTAssertEqual(ComposeDraft.placing(after, in: "\n\n> quoted"), "\n\n-- \nGleb\n\n> quoted")
        XCTAssertEqual(ComposeDraft.placing(end, in: "\n\n> quoted\n"), "\n\n> quoted\n\n-- \nGleb")
        XCTAssertEqual(ComposeDraft.placing(end, in: "\n\n"), "\n\n-- \nGleb", "nothing quoted: the signature alone")
        XCTAssertEqual(ComposeDraft.placing(.none, in: "\n\n> quoted"), "\n\n> quoted")
        XCTAssertEqual(
            ComposeDraft.placing(DraftSignature(text: "", position: .atEnd), in: "\n\n> quoted"), "\n\n> quoted")
    }

    /// A draft's kind: a reply answers a message, a forward forwards one or carries an original.
    func testDraftKinds() {
        XCTAssertEqual(ComposeDraft(accountID: 1).kind, .new)
        XCTAssertEqual(ComposeDraft(accountID: 1, inReplyTo: 7).kind, .reply)
        var forward: ComposeDraft = ComposeDraft(accountID: 1)
        forward.forwardOf = 7
        XCTAssertEqual(forward.kind, .forward)
        var carried: ComposeDraft = ComposeDraft(accountID: 1)
        carried.quoted = QuotedOriginal(html: "<p>x</p>", text: "x")
        XCTAssertEqual(carried.kind, .forward)
        XCTAssertEqual(QuickReplyMode.allCases.map(\.kind), [.reply, .reply, .forward])
    }

    /// New mail starts without the signature when the account does not sign new mail.
    func testNewMailFollowsItsSwitch() {
        XCTAssertEqual(ComposeDraft.new(from: account(Self.standard)).markdown, "\n\n-- \nGleb")
        XCTAssertEqual(ComposeDraft.new(from: account(choices { $0.onNew = false })).markdown, "")
        XCTAssertEqual(ComposeDraft.new(from: account(choices { $0.position = .atEnd })).markdown, "\n\n-- \nGleb")
    }

    // MARK: Switching the sending account

    /// The old account's untouched signature gives way to the new account's, in the new account's place.
    func testSwitchingAccountsMovesTheSignatureToTheNewPlace() {
        let one: DraftSignature = DraftSignature(text: "One", position: .afterText)
        let two: DraftSignature = DraftSignature(text: "Two", position: .atEnd)
        let swap: (String, DraftKind, DraftSignature, DraftSignature) -> String = { text, kind, old, new in
            ComposeDraft.swappingSignature(in: text, kind: kind, from: old, to: new)
        }
        // A reply: above the quote, then below it, and back.
        XCTAssertEqual(swap("\n\n-- \nOne\n\n> quoted", .reply, one, two), "\n\n> quoted\n\n-- \nTwo")
        XCTAssertEqual(swap("Hi\n\n> quoted\n\n-- \nTwo", .reply, two, two), "Hi\n\n> quoted\n\n-- \nTwo")
        XCTAssertEqual(swap("\n\n> quoted\n\n-- \nTwo", .reply, two, one), "\n\n-- \nOne\n\n> quoted")
        // The user already typed above the quote: the new signature cannot go between, so it goes last.
        XCTAssertEqual(swap("Hi\n\n> quoted\n\n-- \nTwo", .reply, two, one), "Hi\n\n> quoted\n\n-- \nOne")
        // An account that does not sign: the old signature leaves, or the new one arrives.
        XCTAssertEqual(swap("\n\n-- \nOne\n\n> quoted", .reply, one, .none), "\n\n> quoted")
        XCTAssertEqual(swap("\n\n> quoted", .reply, .none, one), "\n\n-- \nOne\n\n> quoted")
        XCTAssertEqual(swap("Hi\n\n> quoted", .reply, .none, one), "Hi\n\n> quoted", "no place to put it")
        XCTAssertEqual(swap("Hi\n\n> quoted", .reply, .none, two), "Hi\n\n> quoted\n\n-- \nTwo")
        // An edited signature is left alone, with the rest of the text.
        XCTAssertEqual(swap("Hi\n\n-- \nOne!\n\n> quoted", .reply, one, two), "Hi\n\n-- \nOne!\n\n> quoted")
        // New mail and forwards keep it at the end of the user's text.
        XCTAssertEqual(swap("Hello\n\n-- \nOne", .new, one, two), "Hello\n\n-- \nTwo")
        XCTAssertEqual(swap("Hello", .new, .none, one), "Hello\n\n-- \nOne")
        XCTAssertEqual(swap("FYI\n\n-- \nOne", .forward, one, .none), "FYI", "the new account signs after the original")
        XCTAssertEqual(swap("FYI", .forward, .none, one), "FYI\n\n-- \nOne")
    }

    /// In a compose window, switching to an account that signs replies at
    /// the end moves the untouched signature under the quote.
    func testComposeSwitchUsesEachAccountsChoices() throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", signature: "One")
        service.addAccount(
            id: 2, email: "two@example.com", signature: "Two", signatureOptions: choices { $0.position = .atEnd })
        service.addAccount(
            id: 3, email: "three@example.com", signature: "Three", signatureOptions: choices { $0.onReplies = false })
        let accounts: [AccountInfo] = try service.accounts()
        let info: DraftInfo = DraftInfo(
            accountId: 1, fromAddress: nil, to: ["anna@example.com"], cc: [], bcc: [], subject: "Re: Plan",
            markdown: "\n\n> quoted", inReplyTo: 5, attachments: [])
        let compose: ComposeModel = ComposeModel(
            draft: ComposeDraft.answering(info, signature: accounts[0].draftSignature(for: .reply)), accounts: accounts,
            initialFocus: .body, service: service)
        XCTAssertEqual(compose.draft.markdown, "\n\n-- \nOne\n\n> quoted")
        compose.setAccount(2)
        XCTAssertEqual(compose.draft.markdown, "\n\n> quoted\n\n-- \nTwo")
        compose.setAccount(3)
        XCTAssertEqual(compose.draft.markdown, "\n\n> quoted", "the third account does not sign replies")
        compose.setAccount(1)
        XCTAssertEqual(compose.draft.markdown, "\n\n-- \nOne\n\n> quoted")
    }

    // MARK: Quick reply

    /// A fake with one conversation and an account with the given choices.
    ///
    /// - Parameter choices: The account's signature choices.
    /// - Returns: The model with the conversation open, and the fake.
    private func openConversation(_ choices: SignatureChoices) async -> (AppModel, FakeMailService) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", signature: "Gleb", signatureOptions: choices)
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2, 3], to: 10, read: true)
        service.setThread([1, 2, 3], threadId: 100)
        return (await QuickReplyFixtures.makeModel(service), service)
    }

    /// A quick reply signed at the very end has the signature under the quote.
    func testQuickReplySignsUnderTheQuote() async throws {
        let (model, _) = await openConversation(choices { $0.position = .atEnd })
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Hi")
        XCTAssertEqual(quick.compose.draft.markdown, "Hi\n\n> quoted 1\n\n-- \nGleb")
        XCTAssertTrue(quick.addsSignature)
    }

    /// With replies unsigned, a quick reply has no signature and its
    /// checkbox is unticked; a forward from the same account has the
    /// signature and a ticked checkbox.
    func testQuickReplyFollowsTheSwitchOfItsMode() async throws {
        let (model, _) = await openConversation(choices { $0.onReplies = false })
        await model.perform(.reply)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("Hi")
        XCTAssertEqual(quick.compose.draft.markdown, "Hi\n\n> quoted 1")
        XCTAssertTrue(quick.showsSignatureCheckbox)
        XCTAssertFalse(quick.addsSignature)

        await model.perform(.forward)
        let forward: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        XCTAssertEqual(forward.mode, .forward)
        XCTAssertEqual(forward.compose.draft.markdown, "Hi\n\n-- \nGleb")
        XCTAssertTrue(forward.addsSignature)
    }

    /// A forward signed at the very end keeps the signature out of its text
    /// (the core adds it after the original) with its checkbox ticked; when
    /// the original is removed, the signature is written into the text.
    func testForwardSignedAtTheEndLeavesTheSignatureToTheCore() async throws {
        let (model, _) = await openConversation(choices { $0.position = .atEnd })
        await model.perform(.forward)
        let quick: QuickReplyModel = try XCTUnwrap(model.reader.quickReply)
        quick.setUserText("FYI")
        XCTAssertEqual(quick.compose.draft.markdown, "FYI\n\n")
        XCTAssertNotNil(quick.compose.draft.quoted)
        XCTAssertTrue(quick.addsSignature)

        quick.compose.removeQuotedOriginal()
        XCTAssertNil(quick.compose.draft.quoted)
        XCTAssertEqual(quick.compose.draft.markdown, "FYI\n\n\n\n-- \nGleb")
        quick.compose.removeQuotedOriginal()
        XCTAssertEqual(quick.compose.draft.markdown, "FYI\n\n\n\n-- \nGleb", "nothing left to remove")
    }

    /// The compose window shows the signature under the forwarded original
    /// only while the core will add it there: the account signs forwards at
    /// the very end, the draft carries an original, and its text does not
    /// already hold the signature.
    func testComposeShowsASignatureAddedAfterTheOriginal() throws {
        let forward: DraftInfo = DraftInfo(
            accountId: 1, fromAddress: nil, to: ["anna@example.com"], cc: [], bcc: [], subject: "Fwd: Plan",
            markdown: "\n\n", inReplyTo: nil, forwardOf: 5, attachments: [],
            quoted: QuotedOriginal(html: "<p>See the notes.</p>", text: "See the notes."))
        let compose: (SignatureChoices) throws -> ComposeModel = { choices in
            let service: FakeMailService = FakeMailService()
            service.addAccount(id: 1, email: "me@example.com", signature: "Gleb", signatureOptions: choices)
            service.addAccount(id: 2, email: "two@example.com", signature: "")
            let accounts: [AccountInfo] = try service.accounts()
            return ComposeModel(
                draft: ComposeDraft.answering(forward, signature: accounts[0].draftSignature(for: .forward)),
                accounts: accounts, initialFocus: .to, service: service)
        }
        XCTAssertNil(try compose(Self.standard).signatureAfterOriginal, "after the text: it is in the text")
        XCTAssertNil(try compose(choices { $0.position = .atEnd; $0.onForwards = false }).signatureAfterOriginal)

        let signed: ComposeModel = try compose(choices { $0.position = .atEnd })
        XCTAssertEqual(signed.signatureAfterOriginal, "Gleb")
        signed.setMarkdown("FYI\n\n-- \nGleb")
        XCTAssertNil(signed.signatureAfterOriginal, "the text already carries it, so the core adds nothing")
        signed.setMarkdown("FYI")
        XCTAssertEqual(signed.signatureAfterOriginal, "Gleb")
        signed.setAccount(2)
        XCTAssertNil(signed.signatureAfterOriginal, "the other account has no signature")
        XCTAssertFalse(signed.showsSignatureCheckbox)
        signed.setAccount(1)
        signed.removeQuotedOriginal()
        XCTAssertNil(signed.signatureAfterOriginal, "without the original the signature is in the text")
        XCTAssertEqual(signed.draft.markdown, "FYI\n\n-- \nGleb")
    }

    // MARK: Settings

    /// The rows' wording, and when the place row shows.
    func testWording() {
        XCTAssertEqual(SignatureText.kindsLabel, "Add signature to")
        XCTAssertEqual(DraftKind.allCases.map(SignatureText.title(of:)), ["New mail", "Replies", "Forwards"])
        XCTAssertEqual(
            DraftKind.allCases.map(SignatureText.accessibilityLabel(of:)),
            ["Add signature to new mail", "Add signature to replies", "Add signature to forwards"])
        XCTAssertEqual(SignatureText.positionRow, "In replies and forwards")
        XCTAssertEqual(SignatureText.positions.map(SignatureText.title(of:)), ["After my text", "At the very end"])
        XCTAssertTrue(Self.standard.showsPosition)
        XCTAssertTrue(choices { $0.onReplies = false }.showsPosition)
        XCTAssertFalse(choices { $0.onReplies = false; $0.onForwards = false }.showsPosition)
    }

    /// A checkbox stores the account's choices at once and the accounts reload with them.
    func testASwitchIsStoredAtOnce() async throws {
        let (model, service) = await openConversation(Self.standard)
        await model.changeSignatureChoices(of: 1) { $0.set(false, for: .reply) }
        XCTAssertEqual(service.signatureOptionUpdates.map(\.id), [1])
        XCTAssertEqual(service.signatureOptionUpdates.last?.options, choices { $0.onReplies = false })
        XCTAssertEqual(model.sidebar.accounts.first?.signatureChoices, choices { $0.onReplies = false })
        XCTAssertTrue(model.settings.failedSignatureEdits.isEmpty)

        await model.changeSignatureChoices(of: 99) { $0.onNew = false }
        XCTAssertEqual(service.signatureOptionUpdates.count, 1, "an unknown account changes nothing")
    }

    /// Two switches in quick succession both stay, and so does the last of two changes of one.
    func testQuickChangesAreStoredInTurn() async throws {
        let (model, service) = await openConversation(Self.standard)
        service.hold("setSignatureOptions", .before)
        let first: Task<Void, Never> = Task { await model.changeSignatureChoices(of: 1) { $0.set(false, for: .reply) } }
        try await QuickReplyFixtures.waitUntil { service.isHolding }
        let second: Task<Void, Never> = Task { await model.changeSignatureChoices(of: 1) { $0.set(false, for: .forward) } }
        try await Task.sleep(for: .milliseconds(50))
        let third: Task<Void, Never> = Task { await model.changeSignatureChoices(of: 1) { $0.set(true, for: .reply) } }
        try await Task.sleep(for: .milliseconds(50))
        service.letGo()
        for task in [first, second, third] {
            await task.value
        }
        XCTAssertEqual(service.signatureOptionUpdates.last?.options, choices { $0.onForwards = false })
        XCTAssertEqual(model.sidebar.accounts.first?.signatureChoices, choices { $0.onForwards = false })
        XCTAssertEqual(service.signatureOptionUpdates.count, 3)
    }

    /// The account is removed while its choices are being stored: no failure is left for it.
    func testRemovingTheAccountDuringAChangeLeavesNoFailure() async throws {
        let (model, service) = await openConversation(Self.standard)
        service.hold("setSignatureOptions", .before)
        let change: Task<Void, Never> = Task { await model.changeSignatureChoices(of: 1) { $0.onNew = false } }
        try await QuickReplyFixtures.waitUntil { service.isHolding }
        try await model.removeAccount(1)
        service.letGo()
        await change.value
        XCTAssertTrue(model.settings.failedSignatureEdits.isEmpty)
        XCTAssertTrue(model.sidebar.accounts.isEmpty)
    }

    /// The place menu lists both places with the current one checked; a
    /// choice is stored and closes the menu.
    func testThePlaceMenuStoresTheChoice() async throws {
        let (model, service) = await openConversation(Self.standard)
        let menu: GeneralMenu = .signaturePosition(accountID: 1)
        model.toggleGeneralMenu(menu)
        XCTAssertEqual(model.settings.generalMenu, GeneralMenuState(menu: menu, highlighted: 0))
        XCTAssertEqual(model.generalMenuRows(menu).map(\.title), ["After my text", "At the very end"])
        XCTAssertEqual(model.generalMenuRows(menu).map(\.isCurrent), [true, false])

        model.moveGeneralMenuHighlight(by: 1)
        model.chooseHighlightedGeneralMenuRow()
        XCTAssertNil(model.settings.generalMenu, "a choice closes the menu")
        // The choice is stored in a task of its own: wait for the accounts to reload.
        let limit: Date = Date().addingTimeInterval(5)
        while model.sidebar.accounts.first?.signatureAtEnd != true, Date() < limit {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(service.signatureOptionUpdates.last?.options.position, .atEnd)
        XCTAssertEqual(model.generalMenuRows(menu).map(\.isCurrent), [false, true])
    }

    /// A change that cannot be stored keeps the old choices and shows the
    /// banner for that account; Retry stores the same change.
    func testAFailedChangeOffersRetry() async throws {
        let (model, service) = await openConversation(Self.standard)
        service.failUpdate(with: RimuError.Storage(message: "disk full"))
        await model.changeSignatureChoices(of: 1) { $0.position = .atEnd }
        XCTAssertEqual(model.settings.failedSignatureEdits, [1: SignatureEdit(position: .atEnd)])
        XCTAssertEqual(model.sidebar.accounts.first?.signatureChoices, Self.standard, "nothing was changed")
        XCTAssertEqual(SaveFailure.signature.banner.title, "Couldn't save the signature")

        service.failUpdate(with: nil)
        try await pressRetry(model, 1).value
        XCTAssertFalse(hasBanner(model, 1))
        XCTAssertEqual(model.sidebar.accounts.first?.signatureChoices.position, .atEnd)
    }

    /// Two accounts, Work (1) and Home (2), signing everything after the text.
    ///
    /// - Returns: The app and its service.
    private func twoAccounts() async -> (AppModel, FakeMailService) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "work@example.com", signature: "Gleb", signatureOptions: Self.standard)
        service.addAccount(id: 2, email: "home@example.com", signature: "Gleb", signatureOptions: Self.standard)
        return (await QuickReplyFixtures.makeModel(service), service)
    }

    /// Whether an account's details show the banner.
    ///
    /// - Parameters:
    ///   - model: The app.
    ///   - accountID: The account.
    /// - Returns: Whether they do.
    private func hasBanner(_ model: AppModel, _ accountID: Int64) -> Bool {
        model.settings.failedSignatureEdits[accountID] != nil
    }

    /// Press Retry on the banner an account's details show.
    ///
    /// - Parameters:
    ///   - model: The app.
    ///   - accountID: The account.
    /// - Returns: The retry.
    private func pressRetry(_ model: AppModel, _ accountID: Int64) throws -> Task<Void, Never> {
        let failed: SignatureEdit = try XCTUnwrap(model.settings.failedSignatureEdits[accountID])
        return Task { await model.retrySignatureChoices(failed, of: accountID) }
    }

    /// An account's stored choices, which the app shows too.
    ///
    /// - Parameters:
    ///   - model: The app.
    ///   - service: Its service.
    ///   - accountID: The account.
    /// - Returns: The choices.
    private func stored(_ model: AppModel, _ service: FakeMailService, _ accountID: Int64) throws -> SignatureChoices {
        let account: AccountInfo = try XCTUnwrap(service.accounts().first { $0.id == accountID })
        XCTAssertEqual(model.sidebar.accounts.first { $0.id == accountID }?.signatureChoices, account.signatureChoices)
        return account.signatureChoices
    }

    /// One account's failed change stays, with its Retry, while another
    /// account's is stored, and Retry pressed meanwhile stores it.
    func testAnotherAccountsChangeKeepsAFailure() async throws {
        for isPressedMeanwhile in [true, false] {
            let (model, service) = await twoAccounts()
            service.failUpdate(with: RimuError.Storage(message: "disk full"))
            await model.changeSignatureChoices(of: 1) { $0.set(false, for: .reply) }
            service.failUpdate(with: nil)
            service.hold("setSignatureOptions", .before)
            let other: Task<Void, Never> = Task { await model.changeSignatureChoices(of: 2) { $0.set(false, for: .forward) } }
            try await QuickReplyFixtures.waitUntil { service.isHolding }
            let early: Task<Void, Never>? = isPressedMeanwhile ? try pressRetry(model, 1) : nil
            try await Task.sleep(for: .milliseconds(50))
            service.letGo()
            await other.value
            await early?.value
            if !isPressedMeanwhile {
                try await pressRetry(model, 1).value
            }
            XCTAssertEqual(try stored(model, service, 1), choices { $0.onReplies = false })
            XCTAssertEqual(try stored(model, service, 2), choices { $0.onForwards = false })
            XCTAssertFalse(hasBanner(model, 1))
        }
    }

    /// Changes of two accounts fail: each has its banner, and a Retry is about its own.
    func testTwoAccountsHaveTheirOwnFailures() async throws {
        let (model, service) = await twoAccounts()
        service.failUpdate(with: RimuError.Storage(message: "disk full"))
        await model.changeSignatureChoices(of: 1) { $0.set(false, for: .reply) }
        await model.changeSignatureChoices(of: 2) { $0.position = .atEnd }
        XCTAssertTrue(hasBanner(model, 1))
        XCTAssertTrue(hasBanner(model, 2))
        service.failUpdate(with: nil)
        try await pressRetry(model, 1).value
        XCTAssertEqual(try stored(model, service, 1), choices { $0.onReplies = false })
        XCTAssertEqual(try stored(model, service, 2), Self.standard)
        XCTAssertFalse(hasBanner(model, 1))
        XCTAssertTrue(hasBanner(model, 2))
    }

    /// Another switch of the account is stored after one failed, before Retry
    /// or while it waits: both stay.
    func testRetryKeepsANewerChangeOfAnotherSwitch() async throws {
        for isPressedMeanwhile in [true, false] {
            let (model, service) = await twoAccounts()
            service.failUpdate(with: RimuError.Storage(message: "disk full"))
            await model.changeSignatureChoices(of: 1) { $0.set(false, for: .reply) }
            service.failUpdate(with: nil)
            service.hold("setSignatureOptions", .before)
            let newer: Task<Void, Never> = Task { await model.changeSignatureChoices(of: 1) { $0.set(false, for: .forward) } }
            try await QuickReplyFixtures.waitUntil { service.isHolding }
            let early: Task<Void, Never>? = isPressedMeanwhile ? try pressRetry(model, 1) : nil
            try await Task.sleep(for: .milliseconds(50))
            service.letGo()
            await newer.value
            await early?.value
            if !isPressedMeanwhile {
                try await pressRetry(model, 1).value
            }
            XCTAssertEqual(try stored(model, service, 1), choices { $0.onReplies = false; $0.onForwards = false })
            XCTAssertFalse(hasBanner(model, 1))
        }
    }

    /// Another switch of the account is stored after one failed, but the app
    /// cannot read the accounts again: Retry keeps it, and fails while the
    /// stored choices cannot be read.
    func testRetryKeepsAChangeTheAppCouldNotRead() async throws {
        let (model, service) = await twoAccounts()
        service.failUpdate(with: RimuError.Storage(message: "disk full"))
        await model.changeSignatureChoices(of: 1) { $0.set(false, for: .reply) }
        service.failUpdate(with: nil)
        service.hold("setSignatureOptions", .before)
        let newer: Task<Void, Never> = Task { await model.changeSignatureChoices(of: 1) { $0.set(false, for: .forward) } }
        try await QuickReplyFixtures.waitUntil { service.isHolding }
        service.failReads(of: ["accounts"], with: RimuError.Storage(message: "cannot read"))
        service.letGo()
        await newer.value
        try await pressRetry(model, 1).value
        XCTAssertTrue(hasBanner(model, 1))
        service.failReads(of: [], with: nil)
        try await pressRetry(model, 1).value
        XCTAssertEqual(try stored(model, service, 1), choices { $0.onReplies = false; $0.onForwards = false })
        XCTAssertFalse(hasBanner(model, 1))
    }

    /// The switch that failed is set again, to what is stored already, while
    /// Retry is pressed: the newer value stays, also when it fails as well.
    func testRetryGivesWayToANewerChangeOfTheSameSwitch() async throws {
        for fails in [false, true] {
            let (model, service) = await twoAccounts()
            service.failUpdate(with: RimuError.Storage(message: "disk full"))
            await model.changeSignatureChoices(of: 1) { $0.position = .atEnd }
            service.hold("setSignatureOptions", .before)
            let newer: Task<Void, Never> = Task { await model.changeSignatureChoices(of: 1) { $0.position = .afterText } }
            try await QuickReplyFixtures.waitUntil { service.isHolding }
            service.failUpdate(with: fails ? RimuError.Storage(message: "disk full") : nil)
            let retry: Task<Void, Never> = try pressRetry(model, 1)
            try await Task.sleep(for: .milliseconds(50))
            service.letGo()
            await newer.value
            service.failUpdate(with: nil)
            await retry.value
            XCTAssertEqual(try stored(model, service, 1), Self.standard)
            XCTAssertEqual(hasBanner(model, 1), fails)
        }
    }

    /// Two switches fail one after the other: one Retry stores both.
    func testRetryStoresEverySwitchThatFailed() async throws {
        let (model, service) = await twoAccounts()
        service.failUpdate(with: RimuError.Storage(message: "disk full"))
        await model.changeSignatureChoices(of: 1) { $0.set(false, for: .reply) }
        await model.changeSignatureChoices(of: 1) { $0.set(false, for: .new) }
        service.failUpdate(with: nil)
        try await pressRetry(model, 1).value
        XCTAssertEqual(try stored(model, service, 1), choices { $0.onReplies = false; $0.onNew = false })
        XCTAssertFalse(hasBanner(model, 1))
    }
}
