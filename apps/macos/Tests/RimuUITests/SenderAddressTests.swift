import Foundation
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// Sending from aliases: the compose From menu (Figma 147:14621), the
/// Addresses block and Add address dialog in Settings (147:14859, 147:15032).
@MainActor
final class SenderAddressTests: XCTestCase {
    /// An address.
    ///
    /// - Parameters:
    ///   - email: The address.
    ///   - name: Its display name.
    ///   - main: Whether it is the account's own.
    ///   - isDefault: Whether it is the default.
    /// - Returns: The address.
    private func address(_ email: String, _ name: String, main: Bool = false, isDefault: Bool = false) -> SenderAddressInfo {
        SenderAddressInfo(email: email, displayName: name, isMain: main, isDefault: isDefault)
    }

    /// The frame's accounts: Work (three addresses), Personal (two), OSS (one).
    private var accounts: [AccountInfo] {
        [
            AccountInfo(
                id: 1, email: "gleb@work.example", username: "gleb@work.example", displayName: "Work", signature: "-- Work",
                canSync: true, auth: .password, usesLabels: false,
                addresses: [
                    address("gleb@work.example", "Gleb Vodovozov", main: true, isDefault: true),
                    address("billing@work.example", "Billing"),
                    address("gleb.v@work.example", "Gleb V."),
                ]),
            AccountInfo(
                id: 2, email: "gleb@fastmail.example", username: "gleb@fastmail.example", displayName: "Personal",
                signature: "", canSync: true, auth: .password, usesLabels: false,
                addresses: [
                    address("gleb@fastmail.example", "Gleb Vodovozov", main: true),
                    address("hello@vodovozov.example", "Gleb", isDefault: true),
                ]),
            AccountInfo(
                id: 3, email: "rimu@project.example", username: "rimu@project.example", displayName: "Rimu OSS",
                signature: "", canSync: true, auth: .password, usesLabels: false, addresses: []),
        ]
    }

    // MARK: Pure

    /// An account without listed addresses sends from its own address; own addresses include aliases.
    func testAddresses() {
        let oss: AccountInfo = accounts[2]
        XCTAssertEqual(SenderAddresses.all(of: oss).map(\.email), ["rimu@project.example"])
        XCTAssertEqual(SenderAddresses.defaultAddress(of: oss).email, "rimu@project.example")
        XCTAssertEqual(SenderAddresses.defaultAddress(of: accounts[1]).email, "hello@vodovozov.example")
        XCTAssertEqual(SenderAddresses.address("billing@work.example", of: accounts[0]).displayName, "Billing")
        XCTAssertEqual(SenderAddresses.address(nil, of: accounts[0]).email, "gleb@work.example")
        XCTAssertTrue(SenderAddresses.own(accounts).contains("billing@work.example"))
        XCTAssertEqual(SenderAddresses.fromText(address("a@b.example", "Ann")), "Ann <a@b.example>")
        XCTAssertEqual(SenderAddresses.fromText(address("a@b.example", "")), "a@b.example")
    }

    /// The menu groups addresses by account, marks the current one, and moves with Up and Down.
    func testFromMenu() {
        var menu: FromMenu = FromMenu(accounts: accounts, currentAccount: 1, currentEmail: "gleb@work.example")
        XCTAssertEqual(menu.sections.map(\.name), ["Work", "Personal", "Rimu OSS"])
        XCTAssertEqual(menu.sections.map { $0.items.count }, [3, 2, 1])
        XCTAssertEqual(menu.items.filter(\.isCurrent).map(\.email), ["gleb@work.example"])
        XCTAssertEqual(menu.highlighted?.email, "gleb@work.example", "opens on the current address")
        menu.move(1)
        XCTAssertEqual(menu.highlighted?.email, "billing@work.example")
        menu.move(-5)
        XCTAssertEqual(menu.highlighted?.email, "gleb@work.example", "stops at the top")
        menu.move(10)
        XCTAssertEqual(menu.highlighted?.email, "rimu@project.example", "stops at the bottom")
        XCTAssertEqual(FromMenu.addressCount(accounts), 6)
        let personal: FromMenu = FromMenu(accounts: accounts, currentAccount: 2, currentEmail: "hello@vodovozov.example")
        XCTAssertEqual(personal.sections.map(\.name), ["Personal", "Work", "Rimu OSS"], "the draft's account first")
        XCTAssertEqual(personal.sections.map(\.index), [1, 0, 2], "dot colours keep the sidebar positions")
    }

    /// Row links in Settings: the default shows none; the main address can only become default.
    func testAddressActions() {
        XCTAssertEqual(AddressAction.actions(for: address("a@x", "", main: true, isDefault: true)), [])
        XCTAssertEqual(AddressAction.actions(for: address("a@x", "", main: true)), [.makeDefault])
        XCTAssertEqual(AddressAction.actions(for: address("b@x", "", isDefault: true)), [])
        XCTAssertEqual(AddressAction.actions(for: address("b@x", "")), [.makeDefault, .remove])
    }

    /// Add is possible only with a valid address not already in the list; values are cleaned.
    func testAddAddressForm() {
        var form: AddAddressForm = AddAddressForm(accountID: 1, accountName: "Work", name: "Gleb Vodovozov")
        let existing: [SenderAddressInfo] = accounts[0].addresses
        XCTAssertFalse(form.canAdd(existing: existing))
        form.setEmail("billing@work.example")
        XCTAssertFalse(form.canAdd(existing: existing), "already in the list")
        form.setEmail("sales@work.example\n")
        XCTAssertEqual(form.email, "sales@work.example")
        XCTAssertTrue(form.canAdd(existing: existing))
        form.setEmail("not an address")
        XCTAssertFalse(form.canAdd(existing: existing))
        form.setName("Sales\r\n")
        XCTAssertEqual(form.name, "Sales")
        XCTAssertEqual(form.title, "Add address to Work")
    }

    // MARK: Compose

    /// A compose model over the frame's accounts, writing from Work.
    ///
    /// - Parameter accounts: The accounts.
    /// - Returns: The fake and the model.
    private func makeCompose(_ accounts: [AccountInfo]) -> (FakeMailService, ComposeModel) {
        let service: FakeMailService = FakeMailService()
        let model: ComposeModel = ComposeModel(
            draft: ComposeDraft.new(from: accounts[0]), accounts: accounts, initialFocus: .to, service: service)
        return (service, model)
    }

    /// One address in total: no menu.
    func testSingleAddressHasNoMenu() {
        let (_, model) = makeCompose([accounts[2]])
        XCTAssertFalse(model.canChooseFrom)
        model.openFromMenu()
        XCTAssertNil(model.fromMenu)
    }

    /// Choosing an address keeps it for the draft; one of another account switches the account and signature.
    func testChoosingAnAddress() {
        let (_, model) = makeCompose(accounts)
        XCTAssertTrue(model.canChooseFrom)
        XCTAssertEqual(model.currentFrom?.email, "gleb@work.example", "the account's default")
        XCTAssertTrue(model.draft.markdown.hasSuffix("-- Work"))
        model.openFromMenu()
        model.moveFromMenu(1)
        model.chooseHighlightedFrom()
        XCTAssertNil(model.fromMenu, "choosing closes the menu")
        XCTAssertEqual(model.draft.fromAddress, "billing@work.example")
        XCTAssertEqual(model.info().fromAddress, "billing@work.example")

        model.chooseFrom(accountID: 2, email: "gleb@fastmail.example")
        XCTAssertEqual(model.draft.accountID, 2)
        XCTAssertEqual(model.draft.fromAddress, "gleb@fastmail.example")
        XCTAssertFalse(model.draft.markdown.contains("-- Work"), "the signature swapped")
        XCTAssertEqual(model.currentFrom?.displayName, "Gleb Vodovozov")
    }

    /// The choice is saved with the draft and comes back with it; send passes it.
    func testChoiceIsSavedAndSent() async {
        let (service, model) = makeCompose(accounts)
        model.chooseFrom(accountID: 1, email: "gleb.v@work.example")
        let restored: ComposeDraft = ComposeDraft(info: model.info())
        XCTAssertEqual(restored.fromAddress, "gleb.v@work.example")
        model.setAddresses(.to, "anna@example.com")
        model.setSubject("Hi")
        _ = await model.send()
        XCTAssertEqual(service.sentDrafts.last?.fromAddress, "gleb.v@work.example")
    }

    /// Keys while the menu is open: Up and Down move, Return chooses, Esc closes without choosing.
    func testMenuKeys() {
        let (_, model) = makeCompose(accounts)
        model.openFromMenu()
        XCTAssertEqual(model.handle(.down), .handled)
        XCTAssertEqual(model.handle(.down), .handled)
        XCTAssertEqual(model.handle(.up), .handled)
        XCTAssertEqual(model.handle(.escape), .handled, "Esc closes the menu, not the window")
        XCTAssertNil(model.fromMenu)
        XCTAssertNil(model.draft.fromAddress)
        model.openFromMenu()
        _ = model.handle(.down)
        XCTAssertEqual(model.handle(.accept), .handled)
        XCTAssertEqual(model.draft.fromAddress, "billing@work.example")
        XCTAssertEqual(model.handle(.escape), .close, "with the menu closed Esc closes as before")
    }

    // MARK: The app

    /// A model over a fake with Work (inbox 10) and Personal (inbox 20), Personal's default an alias.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() async throws -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@work.example", displayName: "Gleb Vodovozov")
        service.addAccount(id: 2, email: "gleb@fastmail.example", displayName: "Gleb Vodovozov")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        _ = try service.addSenderAddress(accountId: 2, email: "hello@vodovozov.example", displayName: "Gleb")
        try service.setDefaultSender(accountId: 2, email: "hello@vodovozov.example")
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60))
        )
        await model.loadInitialState()
        return (service, model)
    }

    /// New mail uses the default of the account in view; in the unified view the
    /// "New mail from" account, which is the first account unless one was chosen.
    func testDefaultFromForNewMail() async throws {
        let (_, model) = try await makeApp()
        model.composeNew()
        XCTAssertEqual(model.compose.models.values.first?.currentFrom?.email, "gleb@work.example", "unified: the first account")
        model.compose.remove(try XCTUnwrap(model.compose.models.keys.first))
        await model.selectMailbox(20)
        model.composeNew()
        let draft: ComposeModel = try XCTUnwrap(model.compose.models.values.first)
        XCTAssertEqual(draft.draft.accountID, 2)
        XCTAssertEqual(draft.currentFrom?.email, "hello@vodovozov.example")
    }

    /// Add, make default, remove with undo restoring name and default; the main address is not removable.
    func testSettingsAddresses() async throws {
        let (service, model) = try await makeApp()
        model.beginAddAddress(for: 1)
        XCTAssertEqual(model.settings.addressForm?.name, "Gleb Vodovozov", "prefilled with the account's name")
        model.settings.addressForm?.setEmail("billing@work.example")
        model.settings.addressForm?.setName("Billing")
        await model.submitAddAddress()
        XCTAssertNil(model.settings.addressForm)
        let work: AccountInfo = try XCTUnwrap(model.sidebar.accounts.first { $0.id == 1 })
        XCTAssertEqual(work.addresses.map(\.email), ["gleb@work.example", "billing@work.example"])

        await model.makeDefaultSender("billing@work.example", account: 1)
        XCTAssertEqual(model.sidebar.accounts.first { $0.id == 1 }?.addresses.first { $0.isDefault }?.email, "billing@work.example")

        await model.removeSenderAddress("billing@work.example", account: 1)
        XCTAssertEqual(model.sidebar.accounts.first { $0.id == 1 }?.addresses.map(\.email), ["gleb@work.example"])
        XCTAssertEqual(model.undo.offer?.label, "Removed billing@work.example")
        await model.undoFromBar()
        let restored: [SenderAddressInfo] = try XCTUnwrap(model.sidebar.accounts.first { $0.id == 1 }?.addresses)
        XCTAssertEqual(restored.map(\.email), ["gleb@work.example", "billing@work.example"])
        XCTAssertEqual(restored.last?.displayName, "Billing")
        XCTAssertEqual(restored.first { $0.isDefault }?.email, "billing@work.example", "the default came back")

        let calls: Int = service.calls.filter { $0 == "removeSenderAddress" }.count
        await model.removeSenderAddress("gleb@work.example", account: 1)
        XCTAssertEqual(service.calls.filter { $0 == "removeSenderAddress" }.count, calls, "the main address is not removable")
    }

    /// The list shows an older version: Undo brings back the name and the
    /// default that were stored when the address was removed.
    func testUndoBringsBackTheStoredAddress() async throws {
        let (service, model) = try await makeApp()
        _ = try service.addSenderAddress(accountId: 1, email: "sales@work.example", displayName: "Old")
        await model.sidebar.load()
        _ = try service.addSenderAddress(accountId: 1, email: "sales@work.example", displayName: "New")
        try service.setDefaultSender(accountId: 1, email: "sales@work.example")
        await model.removeSenderAddress("sales@work.example", account: 1)
        await model.undoFromBar()
        let sales: SenderAddressInfo? = try service.accounts().first { $0.id == 1 }?.addresses.last
        XCTAssertEqual(sales?.displayName, "New")
        XCTAssertEqual(sales?.isDefault, true)
    }

    /// Another default was chosen since the removal: it stays.
    func testUndoKeepsADefaultChosenSince() async throws {
        let (service, model) = try await makeApp()
        for name in ["billing", "sales"] {
            _ = try service.addSenderAddress(accountId: 1, email: "\(name)@work.example", displayName: name)
        }
        try service.setDefaultSender(accountId: 1, email: "sales@work.example")
        await model.sidebar.load()
        await model.removeSenderAddress("sales@work.example", account: 1)
        await model.makeDefaultSender("billing@work.example", account: 1)
        await model.startUndo().value
        let work: AccountInfo = try XCTUnwrap(model.sidebar.accounts.first { $0.id == 1 })
        XCTAssertEqual(work.addresses.map(\.email), ["gleb@work.example", "billing@work.example", "sales@work.example"])
        XCTAssertEqual(work.addresses.first { $0.isDefault }?.email, "billing@work.example")
    }

    /// An address that was gone already leaves the list, and nothing is offered.
    func testRemovingAnAddressThatIsGone() async throws {
        let (service, model) = try await makeApp()
        _ = try service.addSenderAddress(accountId: 1, email: "sales@work.example", displayName: "Sales")
        await model.sidebar.load()
        _ = try service.removeSenderAddress(accountId: 1, email: "sales@work.example")
        await model.removeSenderAddress("sales@work.example", account: 1)
        XCTAssertNil(model.undo.offer)
        XCTAssertEqual(model.sidebar.accounts.first { $0.id == 1 }?.addresses.map(\.email), ["gleb@work.example"])
    }

    /// While an address is added the dialog does not change, on screen
    /// either, and Add given again adds nothing; after a failure it takes changes again.
    func testTheAddDialogIsLockedWhileItAdds() async throws {
        let (service, model) = try await makeApp()
        model.beginAddAddress(for: 1)
        model.settings.addressForm?.setEmail("billing@work.example")
        let window: TextFieldsWindow = try await TextFieldsWindow(AddressDialogHost(model: model))
        defer { window.close() }
        let shown: [String] = ["billing@work.example", "Gleb Vodovozov"]
        XCTAssertEqual(window.texts, shown)
        service.addSenderAddressError = RimuError.Storage(message: "disk full")
        service.hold("addSenderAddress", .before)
        let before: Int = service.calls.filter { $0 == "addSenderAddress" }.count
        let adding: Task<Void, Never> = Task { await model.submitAddAddress() }
        try await QuickReplyFixtures.waitUntil { service.isHolding }
        await model.submitAddAddress()
        for place in [0, 1] {
            try await window.type("W", into: place)
        }
        XCTAssertEqual(window.texts, shown)
        XCTAssertEqual(model.settings.addressForm?.email, shown[0])
        XCTAssertEqual(model.settings.addressForm?.name, shown[1])
        service.letGo()
        await adding.value
        XCTAssertEqual(service.calls.filter { $0 == "addSenderAddress" }.count, before + 1)
        try await window.type("Billing", into: 1)
        XCTAssertEqual(model.settings.addressForm?.name, "Billing")
    }

    /// The dialog is cancelled while the address is added and opened again:
    /// the address is there, and the new dialog stays open.
    func testAddingLeavesALaterDialogOpen() async throws {
        let (service, model) = try await makeApp()
        model.beginAddAddress(for: 1)
        model.settings.addressForm?.setEmail("billing@work.example")
        service.hold("addSenderAddress", .before)
        let adding: Task<Void, Never> = Task { await model.submitAddAddress() }
        try await QuickReplyFixtures.waitUntil { service.isHolding }
        model.cancelAddAddress()
        model.beginAddAddress(for: 1)
        model.settings.addressForm?.setEmail("sales@work.example")
        service.letGo()
        await adding.value
        XCTAssertEqual(model.settings.addressForm?.email, "sales@work.example")
        XCTAssertEqual(
            model.sidebar.accounts.first { $0.id == 1 }?.addresses.map(\.email), ["gleb@work.example", "billing@work.example"])
    }

    /// A duplicate or invalid address is not added.
    func testAddRefusesDuplicates() async throws {
        let (service, model) = try await makeApp()
        let before: Int = service.calls.filter { $0 == "addSenderAddress" }.count
        model.beginAddAddress(for: 2)
        model.settings.addressForm?.setEmail("hello@vodovozov.example")
        XCTAssertFalse(model.canAddAddress)
        await model.submitAddAddress()
        XCTAssertNotNil(model.settings.addressForm, "Add stays disabled")
        XCTAssertEqual(service.calls.filter { $0 == "addSenderAddress" }.count, before)
        model.cancelAddAddress()
        XCTAssertNil(model.settings.addressForm)
    }

    /// Mail from an alias reads "You"; the notifier skips it as own mail.
    func testAliasIsMe() async throws {
        let (_, model) = try await makeApp()
        XCTAssertTrue(model.ownAddresses.contains("hello@vodovozov.example"))
        let personal: AccountInfo = try XCTUnwrap(model.sidebar.accounts.first { $0.id == 2 })
        var row: MessageRow = MessageRow(
            id: 1, threadId: 1, date: 1_700_000_000, subject: "s", fromName: "Gleb", fromEmail: "Hello@Vodovozov.example",
            preview: "", hasAttachments: false, isRead: false, isStarred: false, snippet: [], mailboxId: 20, threadCount: 1, meaningOnly: false)
        XCTAssertEqual(MessageFormatting.sender(of: row, ownAddresses: model.ownAddresses), "You")
        XCTAssertFalse(
            NewMailNotifier.shouldNotify(row, account: personal, suppressedThread: nil, now: Date(timeIntervalSince1970: 1_700_000_000)))
        row.fromEmail = "anna@example.com"
        XCTAssertTrue(
            NewMailNotifier.shouldNotify(row, account: personal, suppressedThread: nil, now: Date(timeIntervalSince1970: 1_700_000_000)))
    }

    // MARK: Addresses that differ only in case or in the spelling of the domain

    /// An alias with a capital outside ASCII, its domain in Punycode.
    private static let upper: String = "Rémi@xn--bcher-kva.example"
    /// Another mailbox: the same letters, a small one first.
    private static let lower: String = "rémi@xn--bcher-kva.example"

    /// The Add address dialog refuses the mailbox that is listed, in
    /// either spelling of its domain, and takes the other mailbox.
    func testAddTellsMailboxesApart() {
        var form: AddAddressForm = AddAddressForm(accountID: 1, accountName: "Work", name: "Rémi")
        let existing: [SenderAddressInfo] = [address("gleb@work.example", "Gleb", main: true), address(Self.upper, "Rémi")]
        form.setEmail(Self.lower)
        XCTAssertTrue(form.canAdd(existing: existing), "rémi is not Rémi")
        form.setEmail("Rémi@bücher.example")
        XCTAssertFalse(form.canAdd(existing: existing), "the same mailbox, its domain spelled the other way")
        form.setEmail(Self.upper)
        XCTAssertFalse(form.canAdd(existing: existing))
        form.setEmail("GLEB@Work.Example")
        XCTAssertFalse(form.canAdd(existing: existing), "an ASCII address is the same in any case")
    }

    /// With both aliases, the From menu checks exactly the one the draft
    /// sends from, and the From line, the signing mark and what is queued
    /// are about that one.
    func testComposeTellsAliasesThatDifferInCaseApart() async throws {
        let (service, model) = try await makeApp()
        for alias in [Self.upper, Self.lower] {
            model.beginAddAddress(for: 1)
            model.settings.addressForm?.setEmail(alias)
            XCTAssertTrue(model.canAddAddress, "\(alias) can be added")
            await model.submitAddAddress()
        }
        let work: AccountInfo = try XCTUnwrap(model.sidebar.accounts.first { $0.id == 1 })
        XCTAssertEqual(work.addresses.map(\.email), ["gleb@work.example", Self.upper, Self.lower])
        // Only the address with the capital has a certificate.
        service.outgoingSigningStore.allow(Self.upper, .smime)
        await model.setSignOutgoing(for: 1, .smime)

        let draft: ComposeModel = model.makeComposeModel(ComposeDraft.new(from: work), focus: .body)
        model.compose.track(draft)
        for (chosen, signing) in [(Self.lower, nil), (Self.upper, OutgoingSigning.smime), (Self.lower, nil)] {
            draft.chooseFrom(accountID: 1, email: chosen)
            await draft.signingTask?.value
            XCTAssertEqual(draft.currentFrom?.email, chosen, "the From line")
            XCTAssertEqual(draft.signing, signing, "the mark for \(chosen)")
            draft.openFromMenu()
            let checked: [String] = try XCTUnwrap(draft.fromMenu).items.filter(\.isCurrent).map(\.email)
            XCTAssertEqual(checked, [chosen], "exactly one row is checked")
            XCTAssertEqual(draft.fromMenu?.highlighted?.email, chosen)
            draft.closeFromMenu()
            XCTAssertEqual(try service.signsFrom(accountID: 1, from: draft.draft.fromAddress), signing, "what the core would queue")
        }
        draft.chooseFrom(accountID: 1, email: Self.upper)
        draft.setAddresses(.to, "anna@example.com")
        draft.setSubject("Hi")
        _ = await draft.send()
        XCTAssertEqual(service.sentDrafts.last?.fromAddress, Self.upper)
    }

    /// An address chosen with its domain spelled the other way is the
    /// stored alias, in the From line and in the menu.
    func testAnAliasIsFoundByEitherSpellingOfItsDomain() {
        var work: AccountInfo = accounts[0]
        work.addresses.append(address(Self.upper, "Rémi"))
        XCTAssertEqual(SenderAddresses.address("Rémi@bücher.example", of: work).email, Self.upper)
        XCTAssertEqual(SenderAddresses.address("rémi@bücher.example", of: work).email, "gleb@work.example", "not an alias: the default")
        let menu: FromMenu = FromMenu(accounts: [work], currentAccount: 1, currentEmail: "Rémi@bücher.example")
        XCTAssertEqual(menu.items.filter(\.isCurrent).map(\.email), [Self.upper])
    }

    // MARK: An accented letter typed as one character or as two

    /// `rémi@…` with é as one character.
    private static let composed: String = "r\u{e9}mi@xn--bcher-kva.example"
    /// The same visible text with e and a combining accent: another address to the core.
    private static let decomposed: String = "re\u{301}mi@xn--bcher-kva.example"

    /// The app tells the two spellings apart as the core does: both can
    /// be added, each selection checks exactly one row, and the chosen
    /// address keeps its bytes into what is queued.
    func testComposedAndDecomposedLocalPartsAreTwoAddresses() async throws {
        XCTAssertFalse(SenderAddresses.same(Self.composed, Self.decomposed))
        XCTAssertTrue(SenderAddresses.same(Self.composed, "r\u{e9}mi@b\u{fc}cher.example"))
        let (service, model) = try await makeApp()
        for alias in [Self.composed, Self.decomposed] {
            model.beginAddAddress(for: 1)
            model.settings.addressForm?.setEmail(alias)
            XCTAssertTrue(model.canAddAddress, "the address with bytes \(Array(alias.utf8)) can be added")
            await model.submitAddAddress()
        }
        let work: AccountInfo = try XCTUnwrap(model.sidebar.accounts.first { $0.id == 1 })
        XCTAssertEqual(work.addresses.map { Array($0.email.utf8) }.count, 3)
        // Only the composed one has a certificate.
        service.outgoingSigningStore.allow(Self.composed, .smime)
        await model.setSignOutgoing(for: 1, .smime)

        let draft: ComposeModel = model.makeComposeModel(ComposeDraft.new(from: work), focus: .body)
        model.compose.track(draft)
        for (chosen, signing) in [(Self.decomposed, nil), (Self.composed, OutgoingSigning.smime), (Self.decomposed, nil)] {
            draft.chooseFrom(accountID: 1, email: chosen)
            await draft.signingTask?.value
            let bytes: [UInt8] = Array(chosen.utf8)
            XCTAssertEqual(draft.currentFrom.map { Array($0.email.utf8) }, bytes, "the From line")
            XCTAssertEqual(draft.signing, signing)
            draft.openFromMenu()
            let menu: FromMenu = try XCTUnwrap(draft.fromMenu)
            XCTAssertEqual(menu.items.filter(\.isCurrent).map { Array($0.email.utf8) }, [bytes], "exactly one row is checked")
            XCTAssertEqual(menu.highlighted.map { Array($0.email.utf8) }, bytes)
            XCTAssertEqual(Set(menu.items.map(\.id)).count, menu.items.count, "every row has its own identity")
            // Choosing through the menu's own row keeps the bytes too.
            let row: FromMenuItem = try XCTUnwrap(menu.items.first { Array($0.email.utf8) == bytes })
            draft.highlightFrom(row)
            draft.chooseHighlightedFrom()
            XCTAssertEqual(draft.draft.fromAddress.map { Array($0.utf8) }, bytes)
        }
        draft.setAddresses(.to, "anna@example.com")
        draft.setSubject("Hi")
        _ = await draft.send()
        XCTAssertEqual(service.sentDrafts.last?.fromAddress.map { Array($0.utf8) }, Array(Self.decomposed.utf8))
    }

    /// A store from an older version can still list one mailbox twice,
    /// its domain spelled both ways: the menu checks the row the draft
    /// names and no other.
    func testOneMailboxListedTwiceChecksOneRow() {
        let unicode: String = "r\u{e9}mi@b\u{fc}cher.example"
        var work: AccountInfo = accounts[0]
        work.addresses.append(address(unicode, "Rémi U"))
        work.addresses.append(address(Self.composed, "Rémi P"))
        for chosen in [unicode, Self.composed] {
            let menu: FromMenu = FromMenu(accounts: [work], currentAccount: 1, currentEmail: chosen)
            XCTAssertEqual(menu.items.filter(\.isCurrent).map(\.email), [chosen])
            XCTAssertEqual(SenderAddresses.address(chosen, of: work).displayName, chosen == unicode ? "Rémi U" : "Rémi P")
        }
    }
}

/// The Add address dialog as the Settings window shows it.
private struct AddressDialogHost: View {
    /// The window model.
    let model: AppModel

    /// The dialog, while its form is open.
    var body: some View {
        if let form = model.settings.addressForm {
            AddAddressDialog(model: model, form: form)
        }
    }
}
