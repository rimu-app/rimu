import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The servers looked up for a typed address (`findServers`) and the IMAP
/// security of the "Other IMAP account" form (Figma "Onboarding · Manual
/// IMAP, STARTTLS" 662:97029). All fakes: no network, no Keychain.
@MainActor
final class FindServersTests: XCTestCase {
    /// What is found for example.org in the frame.
    private static let startTls: FoundServers = FoundServers(
        servers: ServerInfo(
            imapHost: "mail.example.org", imapPort: 143, smtpHost: "mail.example.org", smtpPort: 587, imapSecurity: .startTls),
        username: "", source: .mailDomain, outsideDomain: false)

    /// What is found for hosted.example: somebody else's servers and a user name of its own.
    private static let hosted: FoundServers = FoundServers(
        servers: ServerInfo(
            imapHost: "imap.hoster.example", imapPort: 993, smtpHost: "smtp.hoster.example", smtpPort: 465, imapSecurity: .tls),
        username: "gleb-hosted", source: .providerDatabase, outsideDomain: true)

    /// A fake core and an onboarding model on the "Other IMAP account" form.
    ///
    /// - Parameter delay: How long an address must rest before it is looked up.
    /// - Returns: The fake core and the model.
    private func makeForm(delay: Duration = .zero) -> (FakeMailService, OnboardingModel) {
        let service: FakeMailService = FakeMailService()
        service.serverSearches.set(Self.startTls, for: "example.org")
        service.serverSearches.set(Self.hosted, for: "hosted.example")
        let secrets: SecretStore = SecretStore(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
            writer: { _, _, _ in }, keychain: { _, _ in nil })
        let model: OnboardingModel = OnboardingModel(service: service, secrets: secrets, opener: NoURLOpener())
        model.hostingDelay = delay
        model.choose(.other)
        return (service, model)
    }

    /// Wait for the pending search and guess.
    ///
    /// - Parameter model: The model.
    private func settle(_ model: OnboardingModel) async {
        await model.guessTask?.value
        await model.hostingTask?.value
    }

    /// Wait until the fake core was asked a number of times.
    ///
    /// - Parameters:
    ///   - count: The number.
    ///   - service: The fake core.
    private func waitForSearches(_ count: Int, _ service: FakeMailService) async throws {
        for _ in 0..<500 where service.serverSearches.addresses.count < count {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(service.serverSearches.addresses.count, count)
    }

    // MARK: Finding

    /// The servers, their security and the user name fill the form and are what Connect uses.
    func testFoundServersFillTheFormAndAreUsed() async {
        let (service, model) = makeForm()
        model.setEmail("gleb@example.org")
        await settle(model)
        XCTAssertEqual(model.servers, Self.startTls.servers)
        XCTAssertEqual(model.imapSecurity, .startTls)
        XCTAssertEqual(model.username, "gleb@example.org", "no name of its own: the address")
        XCTAssertFalse(model.serversEdited)
        XCTAssertEqual(model.subtitle, "We filled in what we could find for example.org. Check the rest.")

        model.password = "pw"
        _ = await model.connect()
        XCTAssertEqual(service.checkedServers, [Self.startTls.servers])
        XCTAssertEqual(service.addedServers, [Self.startTls.servers])
        XCTAssertEqual(service.serverSearches.mainThreadCalls, 0)
    }

    /// A user name of its own fills the field, which still counts as not edited.
    func testAFoundUsernameIsFilledInAndUsed() async {
        let (service, model) = makeForm()
        model.setEmail("gleb@hosted.example")
        await settle(model)
        XCTAssertEqual(model.username, "gleb-hosted")
        XCTAssertFalse(model.usernameEdited)
        model.password = "pw"
        _ = await model.connect()
        XCTAssertEqual(service.checkedUsernames, ["gleb-hosted"])
        XCTAssertEqual(service.addedUsernames, ["gleb-hosted"])
    }

    /// Typing is not looked up key by key: only the address that rested is.
    func testOnlyTheAddressThatRestsIsLookedUp() async {
        let (service, model) = makeForm(delay: .milliseconds(60))
        for typed in ["gleb@example.o", "gleb@example.or", "gleb@example.org"] {
            model.setEmail(typed)
        }
        await settle(model)
        XCTAssertEqual(service.serverSearches.addresses, ["gleb@example.org"])
    }

    /// Leaving the field looks the address up at once, and only once.
    func testLeavingTheFieldLooksItUpAtOnce() async throws {
        let (service, model) = makeForm(delay: .seconds(600))
        model.addressLeft()
        XCTAssertNil(model.hostingTask, "no address yet")
        model.setEmail("gleb@example.org")
        XCTAssertTrue(service.serverSearches.addresses.isEmpty)
        model.addressLeft()
        await settle(model)
        XCTAssertEqual(model.imapHost, "mail.example.org")
        model.addressLeft()
        await settle(model)
        XCTAssertEqual(service.serverSearches.addresses, ["gleb@example.org"])
    }

    /// An answer for an address that was changed meanwhile is dropped.
    func testALateAnswerForAnotherAddressIsDropped() async throws {
        let (service, model) = makeForm()
        service.serverSearches.hold()
        model.setEmail("gleb@hosted.example")
        let first: Task<Void, Never>? = model.hostingTask
        try await waitForSearches(1, service)
        model.setEmail("gleb@plain.example")
        try await waitForSearches(2, service)
        service.serverSearches.release()
        await first?.value
        await settle(model)
        XCTAssertEqual(model.imapHost, "imap.plain.example")
        XCTAssertEqual(model.username, "gleb@plain.example")
    }

    /// Servers typed while the search runs are kept, and so is the user name that goes with them.
    func testTypedServersAreKept() async throws {
        let (service, model) = makeForm()
        service.serverSearches.hold()
        model.setEmail("gleb@hosted.example")
        try await waitForSearches(1, service)
        model.imapHost = "mine.example"
        service.serverSearches.release()
        await settle(model)
        XCTAssertEqual(model.imapHost, "mine.example")
        XCTAssertEqual(model.username, "gleb@hosted.example")
    }

    /// A typed user name is kept; the servers are filled in.
    func testATypedUsernameIsKept() async throws {
        let (_, model) = makeForm()
        model.setUsername("me")
        model.setEmail("gleb@hosted.example")
        await settle(model)
        XCTAssertEqual(model.username, "me")
        XCTAssertEqual(model.imapHost, "imap.hoster.example")
    }

    /// Another name at the same domain keeps the servers; it is asked about
    /// again only where the user name depends on it.
    func testAnotherNameAtTheSameDomain() async {
        let (service, model) = makeForm()
        model.setEmail("gleb@example.org")
        await settle(model)
        model.setEmail("anna@example.org")
        await settle(model)
        XCTAssertEqual(model.imapHost, "mail.example.org")
        XCTAssertEqual(model.username, "anna@example.org")
        XCTAssertEqual(service.serverSearches.addresses.count, 1)

        model.setEmail("gleb@hosted.example")
        await settle(model)
        model.setEmail("anna@hosted.example")
        XCTAssertEqual(model.imapHost, "imap.hoster.example", "the servers stay meanwhile")
        await settle(model)
        XCTAssertEqual(service.serverSearches.addresses.suffix(2), ["gleb@hosted.example", "anna@hosted.example"])
    }

    // MARK: Shown before the password is sent

    /// While servers may still change under the user's eyes, Connect is off;
    /// the password goes only to servers the form shows.
    func testConnectWaitsForTheSearch() async throws {
        let (service, model) = makeForm()
        service.serverSearches.hold()
        model.setEmail("gleb@hosted.example")
        model.password = "pw"
        XCTAssertFalse(model.canConnect, "from the first key on, not only once it is asked")
        try await waitForSearches(1, service)
        await model.guessTask?.value
        XCTAssertNil(model.connectBlocker, "nothing is missing")
        XCTAssertTrue(model.isWaitingForServers)
        let refused: Int64? = await model.connect()
        XCTAssertNil(refused)
        XCTAssertTrue(service.receivedPasswords.isEmpty)
        XCTAssertEqual(model.password, "pw")

        service.serverSearches.release()
        await settle(model)
        XCTAssertEqual(model.imapHost, "imap.hoster.example")
        XCTAssertTrue(model.canConnect)
        _ = await model.connect()
        XCTAssertEqual(service.checkedServers, [Self.hosted.servers])
    }

    /// Servers the user typed cannot change any more, so nothing is waited for.
    func testTypedServersNeedNoWaiting() async throws {
        let (service, model) = makeForm()
        service.serverSearches.hold()
        model.setEmail("gleb@hosted.example")
        await model.guessTask?.value
        model.password = "pw"
        model.imapHost = "mine.example"
        XCTAssertFalse(model.isWaitingForServers)
        XCTAssertTrue(model.canConnect)
        service.serverSearches.release()
    }

    // MARK: Security

    /// The default port follows the security; a port of the user's own stays.
    func testThePortFollowsTheSecurity() {
        let (_, model) = makeForm()
        XCTAssertEqual(model.imapSecurity, .tls)
        model.chooseImapSecurity(.startTls)
        XCTAssertEqual(model.imapPort, "143")
        XCTAssertEqual(model.imapSecurity, .startTls)
        XCTAssertTrue(model.serversEdited)
        model.chooseImapSecurity(.tls)
        XCTAssertEqual(model.imapPort, "993")
        model.imapPort = "1143"
        model.chooseImapSecurity(.startTls)
        XCTAssertEqual(model.imapPort, "1143")
        XCTAssertEqual(model.servers?.imapSecurity, .startTls)
        model.chooseImapSecurity(.tls)
        XCTAssertEqual(model.imapPort, "1143")
    }

    /// Typing the other security's default port chooses that security, as
    /// the port alone did before; another port keeps the choice.
    func testATypedDefaultPortChoosesItsSecurity() {
        let (_, model) = makeForm()
        model.imapPort = "143"
        XCTAssertEqual(model.imapSecurity, .startTls)
        model.imapPort = "1143"
        XCTAssertEqual(model.imapSecurity, .startTls)
        model.imapPort = "993"
        XCTAssertEqual(model.imapSecurity, .tls)
    }

    /// Stored servers come back exactly, also with an unusual port for their security.
    func testFillKeepsUnusualSecurity() {
        let (_, model) = makeForm()
        for (port, security) in [(UInt16(143), ImapSecurity.tls), (993, .startTls), (2143, .startTls), (993, .tls)] {
            model.fill(
                ServerInfo(imapHost: "a.example", imapPort: port, smtpHost: "b.example", smtpPort: 465, imapSecurity: security))
            XCTAssertEqual(model.servers?.imapPort, port)
            XCTAssertEqual(model.servers?.imapSecurity, security)
            XCTAssertFalse(model.serversEdited)
        }
        model.fill(ServerInfo(imapHost: "a.example", imapPort: 143, smtpHost: "b.example", smtpPort: 465))
        XCTAssertEqual(model.imapSecurity, .startTls, "unsaid: what the port stands for")
    }

    /// The menu: both ways, a check on the current one.
    func testSecurityMenu() {
        XCTAssertEqual(ImapSecurityMenu.rows(current: .startTls).map(\.title), ["TLS", "STARTTLS"])
        XCTAssertEqual(ImapSecurityMenu.rows(current: .startTls).map(\.checked), [false, true])
        for security in ImapSecurityMenu.all {
            XCTAssertEqual(ImapSecurityMenu.security(id: ImapSecurityMenu.title(security)), security)
        }
    }
}
