import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A snapshot run is kept apart from the app in daily use: its own data
/// directory and preferences, no credentials, no service that reaches out.
@MainActor
final class SnapshotModeTests: XCTestCase {
    /// A temporary directory standing in for Application Support.
    private var support: URL!

    override func setUp() async throws {
        support = FileManager.default.temporaryDirectory
            .appendingPathComponent("rimu-snapshot-mode-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: support.appendingPathComponent("Rimu", isDirectory: true), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: support)
    }

    /// The reason a snapshot run may not start with a value of `RIMU_DATA`.
    ///
    /// - Parameter data: The value; `nil` leaves the variable out.
    /// - Returns: The reason, or `nil` when it may start.
    private func refusal(data: String?) -> String? {
        var environment: [String: String] = ["RIMU_SNAPSHOT_DIR": "/tmp/shots"]
        environment["RIMU_DATA"] = data
        return SnapshotMode.refusal(environment: environment, applicationSupport: support)
    }

    /// Without a data directory of its own a snapshot run does not start,
    /// and says which variable to set.
    func testRefusesWithoutADataDirectory() throws {
        XCTAssertTrue(try XCTUnwrap(refusal(data: nil)).contains("RIMU_DATA"))
        XCTAssertNotNil(refusal(data: ""))
    }

    /// The app's own directory is refused under every spelling, as are the
    /// ones of its former names and anything inside them.
    func testRefusesTheAppsOwnDirectory() throws {
        let own: String = support.appendingPathComponent("Rimu").path
        let link: URL = support.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: own))
        for path in [
            own, own + "/", own + "/store", own.replacingOccurrences(of: "Rimu", with: "rimu"), own + "/../Rimu", link.path,
            link.path + "/store", support.path + "/Kitte", support.path + "/Shide",
        ] {
            XCTAssertNotNil(refusal(data: path), path)
        }
    }

    /// A directory made for the run is fine, and other runs are not asked.
    func testAllowsAnotherDirectory() {
        XCTAssertNil(refusal(data: support.appendingPathComponent("Rimu copy").path))
        XCTAssertNil(refusal(data: support.path + "/scratch"))
        XCTAssertNil(SnapshotMode.refusal(environment: [:], applicationSupport: support))
        XCTAssertNil(SnapshotMode.refusal(environment: ["RIMU_SNAPSHOT_DIR": ""], applicationSupport: support))
    }

    /// The launch itself refuses too, before anything is opened.
    func testLaunchIsBlockedOnTheAppsOwnDirectory() async {
        let steps: LaunchSteps = LaunchSteps.snapshot(
            preferences: MemoryPreferences(), environment: ["RIMU_SNAPSHOT_DIR": "/tmp/shots"], applicationSupport: support)
        guard case .blocked = await steps.prepare() else {
            return XCTFail("a snapshot run opened the app's own data directory")
        }
    }

    /// With every normal preference on, mail queued to go out, a scheduled
    /// message due and a password at hand, a snapshot run reads no
    /// credential and starts nothing, at launch, on "check for mail" and
    /// when it quits.
    func testStartsNoServiceAndReadsNoCredential() async throws {
        let directory: URL = support.appendingPathComponent("scratch", isDirectory: true)
        let secrets: URL = directory.appendingPathComponent(SecretStore.devSecretsDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: secrets, withIntermediateDirectories: true)
        try Data("password".utf8).write(to: secrets.appendingPathComponent("me@example.com"))
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addOutboxEntry(id: 30, accountID: 1, subject: "Plan", to: [Person(name: "", email: "lena@example.com")])
        let preferences: MemoryPreferences = MemoryPreferences()
        let general: GeneralSettings = GeneralSettings(store: preferences)
        general.searchByMeaning = true
        AppearanceSettings(store: preferences).showsSenderAvatars = true
        PrivacySettings(store: preferences).updatesTrackerListAutomatically = true
        NotificationSettings(store: preferences).setNotifies(true, for: 1)

        let steps: LaunchSteps = LaunchSteps.snapshot(
            preferences: preferences, environment: ["RIMU_SNAPSHOT_DIR": "/tmp/shots", "RIMU_DATA": directory.path],
            applicationSupport: support)
        let model: AppModel = steps.makeModel(service, DataDirectory(url: directory))
        XCTAssertNil(model.secrets.secret(for: "me@example.com"))
        await steps.start(model)
        await model.receiveMail()
        model.setSearchByMeaning(true)
        model.delivery.schedule(.actions(accountID: 1), after: .zero)
        await model.logos.load("example.com")
        model.beginOnboarding()
        let onboarding: OnboardingModel = try XCTUnwrap(model.onboarding)
        onboarding.hostingDelay = .zero
        onboarding.choose(.other)
        onboarding.setEmail("robin@example.org")
        await onboarding.guessTask?.value
        XCTAssertFalse(onboarding.imapHost.isEmpty, "the guess, which needs no network")
        // Long enough for a loop that did start to make its first call.
        try await Task.sleep(for: .milliseconds(300))
        _ = await model.prepareForQuit(timeout: .seconds(1))
        let queue: [OutboxEntry] = try service.waitingOutbox()
        XCTAssertFalse(queue.isEmpty)
        await model.sendWaitingMail(timeout: .milliseconds(100))
        XCTAssertEqual(try service.waitingOutbox(), queue, "mail in its undo-send delay keeps it")
        await model.stopForQuit()

        let reachingOut: Set<String> = [
            "sync", "startPush", "refreshPush", "refreshTrackerList", "searchModelReady", "downloadSearchModel", "embedStep",
            "recognizeScansStep", "fetchSenderLogo", "loadKeychainIdentities", "sendNow",
            "googleSignInAvailable", "microsoftSignInAvailable", "unsubscribeOneClick",
        ]
        XCTAssertEqual(service.calls.filter(reachingOut.contains), [])
        XCTAssertEqual(service.deliverCalls, [])
        XCTAssertTrue(service.serverSearches.addresses.isEmpty)
        XCTAssertTrue(service.syncPasswords.isEmpty)
        XCTAssertTrue(model.push.running.isEmpty)
        XCTAssertTrue(model.delivery.pending.isEmpty)
        XCTAssertFalse(model.sync.isSyncing)
        XCTAssertNil(model.environment.systemSearch)
        XCTAssertNil(model.activity.searchModel)
    }

    /// The run's preferences start empty, keep what is set and tell
    /// observers, and none of it reaches the user's own.
    func testPreferencesStayInMemory() {
        let key: String = "test.rimu.snapshot.\(UUID().uuidString)"
        let store: MemoryDefaults = MemoryDefaults()
        XCTAssertNil(store.object(forKey: "AppleLanguages"), "nothing of the user's settings shows through")
        let told: XCTKVOExpectation = XCTKVOExpectation(keyPath: "observed", object: store, expectedValue: "yes")
        store.set("yes", forKey: "observed")
        store.set(true, forKey: key)
        wait(for: [told], timeout: 1)
        XCTAssertTrue(store.bool(forKey: key))
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
        XCTAssertNil(MemoryDefaults().object(forKey: key))
        store.removeObject(forKey: key)
        XCTAssertNil(store.object(forKey: key))
    }
}
