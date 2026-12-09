import XCTest
@testable import RimuCore
@testable import RimuUI

/// An account's label (the name the app shows) is kept apart from its
/// display name (the name on sent mail).
@MainActor
final class AccountLabelTests: XCTestCase {
    /// An account with the given names.
    ///
    /// - Parameters:
    ///   - label: Its label.
    ///   - displayName: Its display name.
    /// - Returns: The account.
    private func account(label: String, displayName: String) -> AccountInfo {
        AccountInfo(
            id: 1, email: "me@example.com", username: "me@example.com", displayName: displayName, label: label, signature: "",
            canSync: true, auth: .password, usesLabels: false, addresses: [])
    }

    /// The shown name is the label, else the display name, else the address.
    func testShownNameFallsBack() {
        XCTAssertEqual(AccountText.name(of: account(label: "Work", displayName: "Gleb")), "Work")
        XCTAssertEqual(AccountText.name(of: account(label: "", displayName: "Gleb")), "Gleb")
        XCTAssertEqual(AccountText.name(of: account(label: "", displayName: "")), "me@example.com")
        XCTAssertEqual(AccountText.labelPrompt(of: account(label: "Work", displayName: "Gleb")), "Gleb")
        XCTAssertEqual(AccountText.labelPrompt(of: account(label: "", displayName: "")), "me@example.com")
    }

    /// The label saves on commit (and only when changed); the sidebar, the
    /// Settings list and the pickers then show it, and the name on sent mail
    /// stays as it was.
    func testLabelSavesOnCommitAndShowsEverywhere() async throws {
        let rig: Rig = await Rig.make()
        let editor: AccountEditor = try XCTUnwrap(rig.model.accountEditor(for: 1, signatureDebounce: .zero))
        XCTAssertEqual(editor.label, "")
        XCTAssertEqual(editor.labelPrompt, "Work", "an account without a label shows its display name")

        await editor.commitLabel()
        XCTAssertTrue(rig.service.labelUpdates.isEmpty, "unchanged: nothing saved")

        editor.label = "Office"
        await editor.commitLabel()
        XCTAssertEqual(rig.service.labelUpdates.last?.label, "Office")
        XCTAssertTrue(rig.service.accountUpdates.isEmpty, "the display name is not saved with the label")
        XCTAssertEqual(rig.model.sidebar.sections.first?.name, "Office")
        XCTAssertEqual(rig.model.accountName(1), "Office")
        let account: AccountInfo = try XCTUnwrap(rig.model.sidebar.accounts.first)
        XCTAssertEqual(account.displayName, "Work")
        XCTAssertEqual(SenderAddresses.all(of: account).first?.displayName, "Work", "the From name is not the label")

        editor.displayName = "Gleb"
        await editor.commitName()
        XCTAssertEqual(rig.service.accountUpdates.last?.displayName, "Gleb")
        XCTAssertEqual(rig.model.sidebar.sections.first?.name, "Office", "the label wins over the new name")
        XCTAssertEqual(editor.labelPrompt, "Gleb")

        editor.label = ""
        await editor.commitLabel()
        XCTAssertEqual(rig.service.labelUpdates.last?.label, "")
        XCTAssertEqual(rig.model.sidebar.sections.first?.name, "Gleb", "no label: the display name again")
        XCTAssertEqual(rig.service.mainThreadCalls, 0)
    }

    /// A failed save keeps the typed label and names the field; Retry saves it.
    func testLabelSaveFailure() async throws {
        let rig: Rig = await Rig.make()
        let editor: AccountEditor = try XCTUnwrap(rig.model.accountEditor(for: 1, signatureDebounce: .zero))
        rig.service.failUpdate(with: RimuError.Storage(message: "disk"))
        editor.label = "Office"
        await editor.commitLabel()
        XCTAssertEqual(editor.saveFailure, .label)
        XCTAssertEqual(editor.saveFailure?.banner.title, "Couldn't save the label")
        XCTAssertEqual(editor.label, "Office", "the field keeps the typed text")
        XCTAssertEqual(rig.model.sidebar.sections.first?.name, "Work")

        rig.service.failUpdate(with: nil)
        await editor.retrySave()
        XCTAssertNil(editor.saveFailure)
        XCTAssertEqual(rig.model.sidebar.sections.first?.name, "Office")
    }

    /// Every failure has its own banner title.
    func testEveryFailureHasABanner() {
        let titles: [String] = SaveFailure.allCases.map(\.banner.title)
        XCTAssertEqual(titles, ["Couldn't save the label", "Couldn't save the name", "Couldn't save the signature"])
    }
}
