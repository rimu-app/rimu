import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Microsoft addresses in the "Other IMAP account" form (Figma "Onboarding ·
/// Microsoft address, sign-in offered — Light"): the notice in the checks
/// box's place and "Continue with Microsoft" in Connect's while the IMAP host
/// is Microsoft's, and the MX lookup for a custom domain on Microsoft 365.
/// All fakes: no network, no Keychain.
@MainActor
final class MicrosoftAddressTests: XCTestCase {
    /// A fake core and an onboarding model on the "Other IMAP account" form,
    /// looking domains up without delay.
    ///
    /// - Returns: The fake core and the model.
    private func makeForm() -> (FakeMailService, OnboardingModel) {
        let service: FakeMailService = FakeMailService()
        let keychain: OnboardingPaletteLiveTests.FakeKeychain = OnboardingPaletteLiveTests.FakeKeychain()
        let secrets: SecretStore = SecretStore(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
            writer: { try keychain.write(service: $0, account: $1, password: $2) },
            keychain: { keychain.read(service: $0, account: $1) }
        )
        let opener: UrlOpener = BrowserURLOpener(open: { _ in })
        let model: OnboardingModel = OnboardingModel(service: service, secrets: secrets, opener: opener)
        model.hostingDelay = .zero
        model.choose(.other)
        return (service, model)
    }

    /// Wait for the pending lookup and server guess.
    ///
    /// - Parameter model: The model.
    private func settle(_ model: OnboardingModel) async {
        await model.hostingTask?.value
        await model.guessTask?.value
    }

    /// Which IMAP hosts are Microsoft's: the three Outlook hosts and any host
    /// under office365.com or outlook.com, in any case, trimmed.
    func testMicrosoftHostRule() {
        let microsoft: [String] = [
            "outlook.office365.com", "outlook.office.com", "imap-mail.outlook.com", "OUTLOOK.Office365.com",
            "  outlook.office365.com \n", "eu.outlook.office365.com", "imap.outlook.com", "x.office365.com",
        ]
        for host in microsoft {
            XCTAssertTrue(MicrosoftSetup.isMicrosoftHost(host), host)
        }
        let other: [String] = [
            "", "outlook.com", "office365.com", "imap.gmail.com", "mail.example.org", "outlook.com.evil.example",
            "notoutlook.com", "myoffice365.com", "outlook.office.com.example",
        ]
        for host in other {
            XCTAssertFalse(MicrosoftSetup.isMicrosoftHost(host), host)
        }
    }

    /// An outlook.com address gets the core's Outlook servers, then the
    /// notice; the subtitle and the password label stay as usual. The form
    /// signs in with Microsoft: Connect refuses, and "Continue with
    /// Microsoft" needs no password. Editing the host away brings Connect back.
    func testOutlookAddressShowsTheNoticeAndOffersMicrosoftSignIn() async {
        let (service, model): (FakeMailService, OnboardingModel) = makeForm()
        XCTAssertFalse(model.showsMicrosoftNotice)

        model.name = "Gleb"
        model.setEmail("gleb@outlook.com")
        model.password = "secret"
        await settle(model)

        XCTAssertEqual(model.imapHost, "outlook.office365.com")
        XCTAssertEqual(model.imapPort, "993")
        XCTAssertEqual(model.smtpHost, "smtp-mail.outlook.com")
        XCTAssertEqual(model.smtpPort, "587")
        XCTAssertTrue(model.showsMicrosoftNotice)
        XCTAssertFalse(model.showsGoogleNotice)
        XCTAssertTrue(model.usesMicrosoftSignIn)
        XCTAssertFalse(model.canConnect)
        XCTAssertNil(model.connectBlocker, "nothing is missing: Microsoft sign-in alone replaces Connect")
        XCTAssertTrue(model.canContinueWithMicrosoft)
        model.password = ""
        XCTAssertTrue(model.canContinueWithMicrosoft, "no password is asked for")
        model.password = "secret"
        XCTAssertEqual(model.subtitle, "We filled in what we could find for outlook.com. Check the rest.")
        XCTAssertEqual(model.passwordLabel, "Password or app password")
        XCTAssertEqual(
            MicrosoftSetup.notice, "Outlook and Microsoft 365 sign in on Microsoft’s page, not with a password here.")

        let refused: Int64? = await model.connect()
        XCTAssertNil(refused)
        XCTAssertEqual(model.phase, .editing)
        XCTAssertFalse(service.calls.contains("checkLogin"), "nothing is tried")
        XCTAssertEqual(model.password, "secret", "and the password stays typed")

        model.imapHost = "mail.example.org"
        XCTAssertFalse(model.showsMicrosoftNotice)
        XCTAssertFalse(model.usesMicrosoftSignIn)
        XCTAssertTrue(model.canConnect)
        let added: Int64? = await model.connect()
        XCTAssertNotNil(added)
        XCTAssertTrue(service.calls.contains("checkLogin"))
    }

    /// A host the user types decides too, in any form that is not Gmail's.
    func testTypedHostShowsTheNotice() {
        let (_, model): (FakeMailService, OnboardingModel) = makeForm()
        model.imapHost = "Outlook.Office.com "
        XCTAssertTrue(model.showsMicrosoftNotice)
        model.imapHost = "imap.example.org"
        XCTAssertFalse(model.showsMicrosoftNotice)
    }

    /// A custom domain whose MX records are Microsoft's: unedited servers
    /// become Outlook's (the core's guess for outlook.com), so the notice
    /// shows; the subtitle does not change.
    func testCustomDomainOnMicrosoft365() async {
        let (service, model): (FakeMailService, OnboardingModel) = makeForm()
        service.setMicrosoftHostedDomains(["contoso.example"])

        model.setEmail("gleb@contoso.example")
        await settle(model)

        XCTAssertEqual(service.microsoftLookupAddresses, ["gleb@contoso.example"])
        XCTAssertEqual(service.hostingLookupAddresses, ["gleb@contoso.example"], "Google is asked as before")
        XCTAssertEqual(model.imapHost, "outlook.office365.com")
        XCTAssertEqual(model.smtpHost, "smtp-mail.outlook.com")
        XCTAssertEqual(model.smtpPort, "587")
        XCTAssertFalse(model.serversEdited)
        XCTAssertTrue(model.showsMicrosoftNotice)
        XCTAssertFalse(model.googleHosted)
        XCTAssertEqual(model.subtitle, "We filled in what we could find for contoso.example. Check the rest.")
        XCTAssertEqual(service.mainThreadCalls, 0)

        model.setEmail("gleb@plain.example")
        await settle(model)
        XCTAssertEqual(model.imapHost, "imap.plain.example", "another domain's guess comes back")
        XCTAssertFalse(model.showsMicrosoftNotice)
    }

    /// Servers the user typed are kept when the domain turns out to be Microsoft's.
    func testUserEditedServersAreKept() async {
        let (service, model): (FakeMailService, OnboardingModel) = makeForm()
        service.setMicrosoftHostedDomains(["contoso.example"])
        model.imapHost = "mail.contoso.example"
        model.smtpHost = "out.contoso.example"

        model.setEmail("gleb@contoso.example")
        await settle(model)

        XCTAssertEqual(model.imapHost, "mail.contoso.example")
        XCTAssertFalse(model.showsMicrosoftNotice)
    }

    /// Google's answer is applied as before when the domain is Google's.
    func testGoogleDomainIsUnchanged() async {
        let (service, model): (FakeMailService, OnboardingModel) = makeForm()
        service.setGoogleHostedDomains(["acme.example"])

        model.setEmail("gleb@acme.example")
        await settle(model)

        XCTAssertTrue(model.googleHosted)
        XCTAssertTrue(model.showsGoogleNotice)
        XCTAssertFalse(model.showsMicrosoftNotice)
        XCTAssertEqual(model.imapHost, "imap.gmail.com")
    }

    /// "Sign in again" for a password account keeps working as before: no
    /// Microsoft lookup, no notice and the password form (the design offers
    /// sign-in with Microsoft only in the "Other IMAP account" form).
    func testSignInFixIsUnchanged() async {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "gleb@outlook.com")
        service.setAccountServers(FakeMailService.outlookServerInfo, for: 1)
        let account: AccountInfo = AccountInfo(
            id: 1, email: "gleb@outlook.com", username: "gleb@outlook.com", displayName: "Gleb", signature: "",
            canSync: true, auth: .password, usesLabels: true, addresses: [])
        let keychain: OnboardingPaletteLiveTests.FakeKeychain = OnboardingPaletteLiveTests.FakeKeychain()
        let secrets: SecretStore = SecretStore(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
            writer: { try keychain.write(service: $0, account: $1, password: $2) },
            keychain: { keychain.read(service: $0, account: $1) }
        )
        let model: OnboardingModel = OnboardingModel(
            fixing: account, service: service, secrets: secrets, opener: BrowserURLOpener(open: { _ in }))
        await settle(model)

        XCTAssertEqual(model.imapHost, "outlook.office365.com")
        XCTAssertFalse(model.showsMicrosoftNotice)
        XCTAssertFalse(model.usesMicrosoftSignIn)
        XCTAssertTrue(service.microsoftLookupAddresses.isEmpty)
        model.password = "secret"
        XCTAssertTrue(model.canConnect)
    }
}
