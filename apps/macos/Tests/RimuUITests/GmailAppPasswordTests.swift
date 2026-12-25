import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Gmail with an app password (Figma "Onboarding · Gmail app password"):
/// the Gmail layout, the app password's spaces, Google's refusals, domains
/// whose mail is Google's, and the buttons that open Google's pages. All
/// fakes: no network, no browser, no Keychain.
@MainActor
final class GmailAppPasswordTests: XCTestCase {
    /// An app password as Google shows it, and as it is sent.
    private let spaced: String = "abcd efgh ijkl mnop"
    /// The same app password without its spaces.
    private let joined: String = "abcdefghijklmnop"

    /// The fakes of one run.
    struct Rig {
        /// The core.
        let service: FakeMailService
        /// The Keychain stand-in.
        let keychain: OnboardingPaletteLiveTests.FakeKeychain
        /// URLs the opener was asked to open.
        let opened: LockedBox<[String]>
        /// The secret store over the fake Keychain.
        let secrets: SecretStore
        /// The recording opener.
        let opener: UrlOpener
    }

    /// A fake core, Keychain and recording opener.
    ///
    /// - Returns: The rig.
    private func makeRig() -> Rig {
        let service: FakeMailService = FakeMailService()
        let keychain: OnboardingPaletteLiveTests.FakeKeychain = OnboardingPaletteLiveTests.FakeKeychain()
        let opened: LockedBox<[String]> = LockedBox([])
        let secrets: SecretStore = SecretStore(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
            writer: { try keychain.write(service: $0, account: $1, password: $2) },
            keychain: { keychain.read(service: $0, account: $1) }
        )
        let opener: UrlOpener = BrowserURLOpener(open: { url in opened.update { $0.append(url) } })
        return Rig(service: service, keychain: keychain, opened: opened, secrets: secrets, opener: opener)
    }

    /// An onboarding model on a provider's form, looking domains up without delay.
    ///
    /// - Parameters:
    ///   - rig: The rig.
    ///   - provider: The provider to choose.
    /// - Returns: The model.
    private func makeForm(_ rig: Rig, _ provider: OnboardingModel.Provider) -> OnboardingModel {
        let model: OnboardingModel = OnboardingModel(service: rig.service, secrets: rig.secrets, opener: rig.opener)
        model.hostingDelay = .zero
        model.choose(provider)
        return model
    }

    /// Wait for the pending domain check and server guess.
    ///
    /// - Parameter model: The model.
    private func settle(_ model: OnboardingModel) async {
        await model.hostingTask?.value
        await model.guessTask?.value
    }

    /// A model fixing a password account whose stored IMAP host is given.
    ///
    /// - Parameters:
    ///   - rig: The rig.
    ///   - imapHost: The account's stored IMAP host.
    ///   - auth: The account's sign-in method.
    /// - Returns: The model, after its checks finished.
    private func makeFix(_ rig: Rig, imapHost: String, auth: AuthMethod = .password) async -> OnboardingModel {
        rig.service.addAccount(id: 1, email: "gleb@acme.example", auth: auth)
        rig.service.setAccountServers(
            ServerInfo(imapHost: imapHost, imapPort: 993, smtpHost: "smtp.gmail.com", smtpPort: 465), for: 1)
        let account: AccountInfo = AccountInfo(
            id: 1, email: "gleb@acme.example", username: "gleb@acme.example", displayName: "Gleb", signature: "", canSync: true,
            auth: auth, usesLabels: true, addresses: [])
        let model: OnboardingModel = OnboardingModel(fixing: account, service: rig.service, secrets: rig.secrets, opener: rig.opener)
        await settle(model)
        return model
    }

    // MARK: The app password's shape

    /// Sixteen letters lose their whitespace; anything else is only trimmed.
    func testAppPasswordNormalisation() {
        XCTAssertEqual(FormText.appPassword(spaced), joined)
        XCTAssertEqual(FormText.appPassword(joined), joined)
        XCTAssertEqual(FormText.appPassword("  ABCD efgh\tijkl\u{00A0}mnop\n"), "ABCDefghijklmnop")
        XCTAssertEqual(FormText.appPassword(" abcd efgh ijkl mno "), "abcd efgh ijkl mno", "15 letters: untouched but trimmed")
        XCTAssertEqual(FormText.appPassword("abcd efgh ijkl mnop q"), "abcd efgh ijkl mnop q", "17 letters: untouched")
        XCTAssertEqual(FormText.appPassword("abcd efgh ijkl mno1"), "abcd efgh ijkl mno1", "a digit: not an app password")
        XCTAssertEqual(FormText.appPassword("абвг efgh ijkl mnop"), "абвг efgh ijkl mnop", "letters outside ASCII do not count")
        XCTAssertEqual(FormText.appPassword(" my pass phrase "), "my pass phrase")
        XCTAssertTrue(FormText.looksLikeAppPassword(spaced))
        XCTAssertTrue(FormText.looksLikeAppPassword(joined))
        XCTAssertFalse(FormText.looksLikeAppPassword("abcdefghijklmno"))
        XCTAssertFalse(FormText.looksLikeAppPassword("abcdefghijklmnopq"))
        XCTAssertFalse(FormText.looksLikeAppPassword(""))
    }

    /// Google's IMAP hosts are recognised whatever their case.
    func testGoogleHosts() {
        XCTAssertTrue(GmailSetup.isGoogleHost("imap.gmail.com"))
        XCTAssertTrue(GmailSetup.isGoogleHost(" IMAP.GoogleMail.com "))
        XCTAssertFalse(GmailSetup.isGoogleHost("imap.example.org"))
        XCTAssertFalse(GmailSetup.isGoogleHost("smtp.gmail.com"))
        XCTAssertFalse(GmailSetup.isGoogleHost(""))
    }

    // MARK: The Gmail form

    /// The Gmail form signs in to Gmail's servers with the address and the
    /// app password without its spaces, whatever the hidden fields hold.
    func testGmailFormSendsTheAppPasswordWithoutSpaces() async {
        let rig: Rig = makeRig()
        let model: OnboardingModel = makeForm(rig, .gmail)
        XCTAssertEqual(model.step, .form)
        XCTAssertTrue(model.usesGmailGuide)
        XCTAssertEqual(model.title, "Gmail account")
        XCTAssertEqual(
            model.subtitle,
            "Gmail signs in with an app password: 16 letters that Google makes for Rimu. "
                + "Your normal Google password does not work here.")
        XCTAssertEqual(model.passwordLabel, "App password")
        XCTAssertEqual(model.connectBlocker, "Enter your e-mail address.")
        model.name = "Gleb"
        model.setEmail("gleb@workspace.example")
        model.setUsername("someone-else")
        await settle(model)
        XCTAssertEqual(model.connectBlocker, "Enter the app password.")
        model.password = spaced
        XCTAssertNil(model.connectBlocker)

        let id: Int64? = await model.connect()

        XCTAssertNotNil(id)
        XCTAssertEqual(rig.service.receivedPasswords, [joined])
        XCTAssertEqual(rig.service.checkedServers, [FakeMailService.googleServerInfo])
        XCTAssertEqual(rig.service.addedServers, [FakeMailService.googleServerInfo])
        XCTAssertEqual(rig.service.checkedUsernames, ["gleb@workspace.example"], "the user name is the address")
        XCTAssertEqual(rig.service.checkedAuth, [.password])
        XCTAssertEqual(rig.keychain.read(service: SecretStore.keychainService, account: "gleb@workspace.example"), joined)
        XCTAssertEqual(rig.service.serverSearches.addresses, [], "the Gmail form looks no domain up")
        XCTAssertEqual(rig.service.mainThreadCalls, 0)
    }

    /// An app password typed without spaces signs in the same way.
    func testGmailFormSendsAJoinedAppPasswordAsItIs() async {
        let rig: Rig = makeRig()
        let model: OnboardingModel = makeForm(rig, .gmail)
        model.setEmail("gleb@gmail.com")
        model.password = joined
        await model.connect()
        XCTAssertEqual(rig.service.receivedPasswords, [joined])
    }

    /// A Gmail address in the other-IMAP form gets the same treatment: the host decides.
    func testGoogleHostInTheOtherFormLosesTheSpaces() async {
        let rig: Rig = makeRig()
        let model: OnboardingModel = makeForm(rig, .other)
        model.setEmail("gleb@gmail.com")
        await settle(model)
        XCTAssertEqual(model.imapHost, "imap.gmail.com")
        model.password = spaced
        await model.connect()
        XCTAssertEqual(rig.service.receivedPasswords, [joined])
    }

    /// Any other host gets the password with its inner spaces.
    func testOtherHostsKeepInnerSpaces() async {
        let rig: Rig = makeRig()
        let model: OnboardingModel = makeForm(rig, .other)
        model.setEmail("gleb@example.org")
        await settle(model)
        model.password = spaced
        await model.connect()
        XCTAssertEqual(rig.service.receivedPasswords, [spaced])
        XCTAssertEqual(rig.keychain.read(service: SecretStore.keychainService, account: "gleb@example.org"), spaced)
    }

    // MARK: Refusals

    /// The two Google texts and the plain one, word for word.
    func testErrorTexts() {
        XCTAssertEqual(
            OnboardingError.googlePassword(looksLikeAppPassword: false).text,
            "Google refused this password. Gmail accepts only an app password here, not your normal Google password. "
                + "Create one with Open App passwords and paste it.")
        XCTAssertEqual(
            OnboardingError.googlePassword(looksLikeAppPassword: true).text,
            "Google refused this app password. Check the address and that all 16 letters were copied, "
                + "or create a new one: app passwords stop working when the Google password changes.")
        XCTAssertEqual(OnboardingError.login("x").text, "The server refused the address or password. Check them.")
    }

    /// A refusal is grouped by host and by the shape of what was sent.
    func testClassification() {
        let refused: RimuError = RimuError.Login(message: "AUTHENTICATIONFAILED")
        XCTAssertEqual(OnboardingError.classify(refused, auth: .password, appPasswordShape: nil), .login("AUTHENTICATIONFAILED"))
        XCTAssertEqual(
            OnboardingError.classify(refused, auth: .password, appPasswordShape: false),
            .googlePassword(looksLikeAppPassword: false))
        XCTAssertEqual(
            OnboardingError.classify(refused, auth: .password, appPasswordShape: true),
            .googlePassword(looksLikeAppPassword: true))
        XCTAssertEqual(OnboardingError.classify(refused, auth: .google), .googleRefused("AUTHENTICATIONFAILED"))
        XCTAssertEqual(
            OnboardingError.classify(RimuError.Network(message: "down"), auth: .password, appPasswordShape: true), .network("down"))
    }

    /// Google refusing a normal password says so; refusing 16 letters says
    /// to check them; another host keeps the plain text. No text or state
    /// carries the secret.
    func testRefusalsThroughTheForm() async {
        let rig: Rig = makeRig()
        rig.service.failLogin(with: RimuError.Login(message: "AUTHENTICATIONFAILED"))
        let gmail: OnboardingModel = makeForm(rig, .gmail)
        gmail.setEmail("gleb@gmail.com")

        gmail.password = "my normal pass"
        await gmail.connect()
        XCTAssertEqual(gmail.phase, .failed(.googlePassword(looksLikeAppPassword: false)))
        XCTAssertEqual(gmail.password, "")
        XCTAssertFalse(String(describing: gmail.phase).contains("my normal pass"))

        gmail.password = spaced
        await gmail.connect()
        XCTAssertEqual(gmail.phase, .failed(.googlePassword(looksLikeAppPassword: true)))
        XCTAssertFalse(String(describing: gmail.phase).contains(joined))
        XCTAssertFalse(String(describing: gmail.phase).contains(spaced))

        let other: OnboardingModel = makeForm(rig, .other)
        other.setEmail("gleb@example.org")
        await settle(other)
        other.password = spaced
        await other.connect()
        XCTAssertEqual(other.phase, .failed(.login("AUTHENTICATIONFAILED")))

        let typedGmail: OnboardingModel = makeForm(rig, .other)
        typedGmail.setEmail("gleb@gmail.com")
        await settle(typedGmail)
        typedGmail.password = "my normal pass"
        await typedGmail.connect()
        XCTAssertEqual(typedGmail.phase, .failed(.googlePassword(looksLikeAppPassword: false)), "the host decides, not the form")
    }

    // MARK: Domains whose mail is Google's

    /// A domain whose mail is Google's gets Gmail's servers, the notice, the
    /// "App password" label and its own subtitle; another domain undoes all of it.
    func testGoogleHostedDomainFillsGmailServersAndShowsTheNotice() async {
        let rig: Rig = makeRig()
        rig.service.setGoogleHostedDomains(["acme.example"])
        let model: OnboardingModel = makeForm(rig, .other)
        XCTAssertFalse(model.showsGoogleNotice)
        XCTAssertEqual(model.passwordLabel, "Password or app password")

        model.setEmail("Gleb@Acme.example")
        await settle(model)

        XCTAssertTrue(model.googleHosted)
        XCTAssertTrue(model.showsGoogleNotice)
        XCTAssertEqual(model.imapHost, "imap.gmail.com")
        XCTAssertEqual(model.imapPort, "993")
        XCTAssertEqual(model.smtpHost, "smtp.gmail.com")
        XCTAssertEqual(model.smtpPort, "465")
        XCTAssertFalse(model.serversEdited)
        XCTAssertEqual(model.username, "Gleb@Acme.example")
        XCTAssertEqual(model.passwordLabel, "App password")
        XCTAssertEqual(
            model.subtitle, "Acme.example gets its mail through Google, so we filled in Gmail’s servers. Check the rest.")
        XCTAssertEqual(rig.service.serverSearches.addresses, ["Gleb@Acme.example"])
        XCTAssertEqual(rig.service.mainThreadCalls + rig.service.serverSearches.mainThreadCalls, 0)

        model.setEmail("gleb2@acme.example")
        await settle(model)
        XCTAssertTrue(model.googleHosted, "the same domain is not asked about again")
        XCTAssertEqual(rig.service.serverSearches.addresses.count, 1)
        XCTAssertEqual(model.imapHost, "imap.gmail.com")

        model.setEmail("gleb@plain.example")
        XCTAssertFalse(model.googleHosted, "the answer for another domain is dropped at once")
        await settle(model)
        XCTAssertFalse(model.googleHosted)
        XCTAssertFalse(model.showsGoogleNotice)
        XCTAssertEqual(model.imapHost, "imap.plain.example", "unedited servers follow the guess again")
        XCTAssertEqual(model.smtpHost, "smtp.plain.example")
        XCTAssertEqual(model.passwordLabel, "Password or app password")
        XCTAssertEqual(model.subtitle, "We filled in what we could find for plain.example. Check the rest.")
    }

    /// The notice hides while an attempt runs or has failed (the checks box
    /// takes its place) and the app password loses its spaces on this path too.
    func testNoticeGivesWayToTheChecks() async {
        let rig: Rig = makeRig()
        rig.service.setGoogleHostedDomains(["acme.example"])
        rig.service.failLogin(with: RimuError.Login(message: "no"))
        let model: OnboardingModel = makeForm(rig, .other)
        model.setEmail("gleb@acme.example")
        await settle(model)
        XCTAssertTrue(model.showsGoogleNotice)
        XCTAssertEqual(
            model.subtitle, "acme.example gets its mail through Google, so we filled in Gmail’s servers. Check the rest.")

        model.password = spaced
        await model.connect()

        XCTAssertEqual(model.phase, .failed(.googlePassword(looksLikeAppPassword: true)))
        XCTAssertFalse(model.showsGoogleNotice)
        XCTAssertEqual(rig.service.receivedPasswords, [joined])
        XCTAssertEqual(rig.service.checkedServers, [FakeMailService.googleServerInfo])
    }

    /// Servers the user typed are kept; the notice still shows, and the
    /// subtitle does not claim they were filled in.
    func testUserEditedServersAreNotOverwritten() async {
        let rig: Rig = makeRig()
        rig.service.setGoogleHostedDomains(["acme.example"])
        let model: OnboardingModel = makeForm(rig, .other)
        model.imapHost = "mail.acme.example"
        model.smtpHost = "out.acme.example"
        XCTAssertTrue(model.serversEdited)

        model.setEmail("gleb@acme.example")
        await settle(model)

        XCTAssertTrue(model.googleHosted)
        XCTAssertTrue(model.showsGoogleNotice)
        XCTAssertEqual(model.imapHost, "mail.acme.example")
        XCTAssertEqual(model.smtpHost, "out.acme.example")
        XCTAssertTrue(model.serversEdited)
        XCTAssertFalse(model.subtitle.contains("Gmail"))
    }

    /// An address that is not valid yet is not looked up, and neither is one on the Gmail form.
    func testOnlyValidAddressesOnTheOtherFormsAreLookedUp() async {
        let rig: Rig = makeRig()
        rig.service.setGoogleHostedDomains(["acme.example"])
        let model: OnboardingModel = makeForm(rig, .other)
        model.setEmail("gleb@")
        await settle(model)
        model.setEmail("gleb")
        await settle(model)
        XCTAssertEqual(rig.service.serverSearches.addresses, [])
        XCTAssertFalse(model.googleHosted)

        let gmail: OnboardingModel = makeForm(rig, .gmail)
        gmail.setEmail("gleb@acme.example")
        await settle(gmail)
        XCTAssertEqual(rig.service.serverSearches.addresses, [])
        XCTAssertFalse(gmail.showsGoogleNotice)
    }

    /// "How to get one" switches to the Gmail layout and keeps what was
    /// typed; Back returns to the welcome screen.
    func testHowToGetOneSwitchesToTheGmailLayout() async {
        let rig: Rig = makeRig()
        rig.service.setGoogleHostedDomains(["acme.example"])
        let model: OnboardingModel = makeForm(rig, .other)
        model.name = "Gleb"
        model.setEmail("gleb@acme.example")
        await settle(model)
        model.password = "typed so far"
        XCTAssertEqual(model.title, "Other IMAP account")

        model.showGmailGuide()

        XCTAssertEqual(model.step, .form)
        XCTAssertEqual(model.provider, .gmail)
        XCTAssertTrue(model.usesGmailGuide)
        XCTAssertFalse(model.showsGoogleNotice)
        XCTAssertEqual(model.title, "Gmail account")
        XCTAssertEqual(model.subtitle, GmailSetup.subtitle)
        XCTAssertEqual(model.name, "Gleb")
        XCTAssertEqual(model.email, "gleb@acme.example")
        XCTAssertEqual(model.password, "typed so far")

        model.password = spaced
        await model.connect()
        XCTAssertEqual(rig.service.checkedServers, [FakeMailService.googleServerInfo])
        XCTAssertEqual(rig.service.receivedPasswords.first, joined)

        let again: OnboardingModel = makeForm(rig, .other)
        again.setEmail("gleb@acme.example")
        await settle(again)
        again.showGmailGuide()
        again.back()
        XCTAssertEqual(again.step, .welcome)
        XCTAssertEqual(again.password, "")
    }

    // MARK: Google's pages

    /// The guide's buttons open exactly Google's two pages, through the model's opener.
    func testButtonsOpenGooglePages() {
        let rig: Rig = makeRig()
        let model: OnboardingModel = makeForm(rig, .gmail)
        model.openAppPasswords()
        XCTAssertEqual(rig.opened.value, ["https://myaccount.google.com/apppasswords"])
        model.openTwoStepVerification()
        XCTAssertEqual(
            rig.opened.value,
            ["https://myaccount.google.com/apppasswords", "https://myaccount.google.com/signinoptions/two-step-verification"])
    }

    /// The guide's texts, word for word.
    func testGuideTexts() {
        XCTAssertEqual(
            GmailSetup.steps,
            [
                "Turn on 2-Step Verification for your Google account, if it is not on yet.",
                "Create an app password and name it Rimu. Google shows 16 letters.",
                "Paste them into App password. Spaces do not matter.",
            ])
        XCTAssertEqual(GmailSetup.serversCaption, "Servers are set for you: imap.gmail.com · 993 and smtp.gmail.com · 465.")
        XCTAssertEqual(GmailSetup.hostedNotice, "Google needs an app password here, not your Google password.")
    }

    // MARK: Snapshot samples

    /// Every snapshot state opens Add Account on the form it names, without a core call that connects.
    func testSnapshotSamplesShowTheirStates() async {
        for state: OnboardingSnapshotSample.State in OnboardingSnapshotSample.State.allCases {
            let rig: Rig = makeRig()
            let app: AppModel = AppModel(service: rig.service, secrets: rig.secrets, searchDebounce: .zero)
            await app.loadInitialState()

            OnboardingSnapshotSample.show(state, in: app)

            guard let onboarding: OnboardingModel = app.onboarding else {
                XCTFail("no onboarding for \(state.rawValue)")
                continue
            }
            switch state {
            case .googleFix:
                XCTAssertEqual(onboarding.step, .google)
            case .searchByMeaning:
                XCTAssertEqual(onboarding.step, .meaning)
                XCTAssertFalse(onboarding.isFinished)
            case .switchAppPassword:
                XCTAssertTrue(onboarding.switchingToAppPassword)
                XCTAssertTrue(onboarding.usesGmailGuide)
            case .editServers:
                await settle(onboarding)
                XCTAssertTrue(onboarding.editsServers)
                XCTAssertEqual(onboarding.imapHost, "imap.fastmail.example")
                XCTAssertTrue(onboarding.keepsSavedPassword)
            case .other:
                XCTAssertFalse(onboarding.usesGmailGuide)
                XCTAssertFalse(onboarding.showsGoogleNotice)
            case .startTls, .startTlsMenu:
                await settle(onboarding)
                XCTAssertEqual(onboarding.imapHost, "mail.example.org")
                XCTAssertEqual(onboarding.imapPort, "143")
                XCTAssertEqual(onboarding.imapSecurity, .startTls)
                XCTAssertTrue(onboarding.canConnect)
                XCTAssertTrue(rig.service.serverSearches.addresses.isEmpty)
            case .gmail:
                XCTAssertTrue(onboarding.usesGmailGuide)
                XCTAssertNil(onboarding.connectBlocker)
                XCTAssertEqual(onboarding.phase, .editing)
            case .gmailRefused:
                XCTAssertTrue(onboarding.usesGmailGuide)
                XCTAssertEqual(onboarding.phase, .failed(.googlePassword(looksLikeAppPassword: false)))
            case .gmailRefusedAppPassword:
                XCTAssertTrue(onboarding.usesGmailGuide)
                XCTAssertEqual(onboarding.phase, .failed(.googlePassword(looksLikeAppPassword: true)))
            case .googleHosted:
                XCTAssertTrue(onboarding.showsGoogleNotice)
                XCTAssertEqual(onboarding.imapHost, "imap.gmail.com")
                XCTAssertEqual(onboarding.passwordLabel, "App password")
            case .microsoft:
                await settle(onboarding)
                XCTAssertEqual(onboarding.imapHost, "outlook.office365.com")
                XCTAssertTrue(onboarding.showsMicrosoftNotice)
                XCTAssertFalse(onboarding.canConnect)
                XCTAssertTrue(onboarding.canContinueWithMicrosoft)
            case .microsoftSignIn:
                XCTAssertEqual(onboarding.step, .microsoft)
                XCTAssertEqual(onboarding.title, "Sign in with Outlook")
                XCTAssertTrue(onboarding.canContinueWithMicrosoft)
            case .microsoftWaiting:
                XCTAssertEqual(onboarding.step, .microsoft)
                XCTAssertEqual(onboarding.phase, .waitingForBrowser)
            case .microsoftRefused:
                XCTAssertEqual(onboarding.step, .microsoft)
                XCTAssertEqual(onboarding.phase, .failed(.microsoftRefused("")))
            case .microsoftFix:
                XCTAssertEqual(onboarding.step, .microsoft)
                XCTAssertEqual(onboarding.title, "Sign in again")
            case .welcome:
                XCTAssertEqual(onboarding.step, .welcome)
            }
            XCTAssertFalse(rig.service.calls.contains("signInWithMicrosoft"), state.rawValue)
            // The pictures show nobody: an invented name, and an address that is reserved or cannot be a person's.
            XCTAssertTrue(["", "Robin Vale"].contains(onboarding.name), state.rawValue)
            XCTAssertTrue(
                ["", "robin@gmail.com", "you@outlook.com"].contains(onboarding.email)
                    || onboarding.email.hasSuffix(".example") || onboarding.email.hasSuffix("@example.org"),
                state.rawValue)
            XCTAssertFalse(rig.service.calls.contains("checkLogin"), state.rawValue)
            XCTAssertFalse(rig.service.calls.contains("addAccount"), state.rawValue)
        }
    }

    // MARK: Signing in again

    /// Fixing a password account on one of Google's IMAP hosts shows the
    /// Gmail layout under "Sign in again"; any other host keeps the plain form.
    func testFixingAGmailPasswordAccountShowsTheGuide() async {
        for host: String in ["imap.gmail.com", "imap.googlemail.com"] {
            let rig: Rig = makeRig()
            let model: OnboardingModel = await makeFix(rig, imapHost: host)
            XCTAssertEqual(model.step, .form)
            XCTAssertTrue(model.usesGmailGuide, host)
            XCTAssertEqual(model.title, "Sign in again")
            XCTAssertEqual(model.subtitle, GmailSetup.subtitle)
            model.password = spaced
            await model.connect()
            XCTAssertEqual(rig.service.receivedPasswords, [joined])
            XCTAssertEqual(rig.service.checkedServers, [FakeMailService.googleServerInfo])
        }

        let rig: Rig = makeRig()
        let plain: OnboardingModel = await makeFix(rig, imapHost: "imap.acme.example")
        XCTAssertEqual(plain.step, .form)
        XCTAssertFalse(plain.usesGmailGuide)
        XCTAssertEqual(plain.subtitle, "The server refused the saved password. Enter it again.")
    }

    /// Fixing an account that signs in with Google still opens the Google step.
    func testFixingAGoogleSignInAccountOpensTheGoogleStep() async {
        let rig: Rig = makeRig()
        let model: OnboardingModel = await makeFix(rig, imapHost: "imap.gmail.com", auth: .google)
        XCTAssertEqual(model.step, .google)
        XCTAssertFalse(model.usesGmailGuide)
        XCTAssertEqual(model.title, "Sign in again")
        XCTAssertEqual(rig.service.hostingLookupAddresses, [])
    }
}
