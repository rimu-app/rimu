import Foundation
import ShideCore
import XCTest

@testable import ShideUI

/// The tracker list refresh: what the Activity log records, the
/// "update automatically" preference, and the launch-and-daily schedule.
@MainActor
final class TrackerListTests: XCTestCase {
    /// A model over a fake with no accounts.
    ///
    /// - Parameter preferences: The preference store.
    /// - Returns: The fake and the model.
    private func makeApp(preferences: MemoryPreferences = MemoryPreferences()) -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: preferences, dock: NoDockBadge(), notifications: NoNotifications(), isAppActive: { false },
                activateApp: {})
        )
        return (service, model)
    }

    /// Only a new list and a failure are logged, with no account.
    func testOnlyUpdatesAndFailuresAreLogged() throws {
        let now: Date = Date(timeIntervalSince1970: 1_800_000_000)
        let updated: ActivityEntry = try XCTUnwrap(
            ActivityEvents.trackerList(
                outcome: .updated(vendors: 1_204, patterns: 3_000, revision: 2_027_010_100),
                duration: .milliseconds(400), now: now, locale: Locale(identifier: "en_US")))
        XCTAssertEqual(updated.status, .done)
        XCTAssertEqual(updated.text, "Updated the tracker list")
        XCTAssertEqual(updated.result, "1,204 trackers · \(ActivityFormat.duration(.milliseconds(400)))")
        XCTAssertNil(updated.accountID)
        XCTAssertNil(updated.accountName)

        let failed: ActivityEntry = try XCTUnwrap(
            ActivityEvents.trackerList(outcome: .failed(reason: "HTTP 500"), duration: .seconds(1), now: now))
        XCTAssertEqual(failed.status, .error)
        XCTAssertEqual(failed.text, "Couldn't update the tracker list")
        XCTAssertEqual(failed.detail, ActivityErrorDetail(host: nil, message: "HTTP 500", fixable: false))
        XCTAssertNil(failed.accountID)

        for quiet: TrackerListRefresh in [.unchanged(revision: 1), .notDue(checkedAt: 1), .notConfigured] {
            XCTAssertNil(ActivityEvents.trackerList(outcome: quiet, duration: .zero, now: now), "\(quiet)")
        }
    }

    /// A refresh runs off the main thread and logs what the core returned.
    func testRefreshLogsTheOutcome() async {
        let (service, model): (FakeMailService, AppModel) = makeApp()
        service.setTrackerListRefreshes([
            .updated(vendors: 20, patterns: 79, revision: 2), .unchanged(revision: 2), .failed(reason: "offline"),
        ])
        let first: TrackerListRefresh? = await model.refreshTrackerList()
        XCTAssertEqual(first, .updated(vendors: 20, patterns: 79, revision: 2))
        _ = await model.refreshTrackerList()
        _ = await model.refreshTrackerList()
        XCTAssertEqual(
            model.activity.entries.map(\.text), ["Couldn't update the tracker list", "Updated the tracker list"],
            "newest first; unchanged logs nothing")
        XCTAssertEqual(service.calls.filter { $0 == "refreshTrackerList" }.count, 3)
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// With no URL configured nothing is logged.
    func testNotConfiguredLogsNothing() async {
        let (_, model): (FakeMailService, AppModel) = makeApp()
        let outcome: TrackerListRefresh? = await model.refreshTrackerList()
        XCTAssertEqual(outcome, .notConfigured)
        XCTAssertTrue(model.activity.entries.isEmpty)
    }

    /// The preference defaults to on, is kept, and off means no check at all.
    func testAutomaticUpdatesCanBeTurnedOff() async {
        let preferences: MemoryPreferences = MemoryPreferences()
        XCTAssertTrue(PrivacySettings(store: preferences).updatesTrackerListAutomatically)
        PrivacySettings(store: preferences).updatesTrackerListAutomatically = false
        XCTAssertFalse(PrivacySettings(store: preferences).updatesTrackerListAutomatically, "kept")

        let (service, model): (FakeMailService, AppModel) = makeApp(preferences: preferences)
        service.setTrackerListRefreshes([.failed(reason: "offline")])
        let outcome: TrackerListRefresh? = await model.refreshTrackerList()
        XCTAssertNil(outcome)
        XCTAssertFalse(service.calls.contains("refreshTrackerList"))
        XCTAssertTrue(model.activity.entries.isEmpty)
    }

    /// The schedule checks at once and then after each interval.
    func testScheduleChecksAtOnceAndRepeats() async throws {
        let (service, model): (FakeMailService, AppModel) = makeApp()
        model.startTrackerListSchedule(every: .milliseconds(20))
        let deadline: Date = Date().addingTimeInterval(5)
        while service.calls.filter({ $0 == "refreshTrackerList" }).count < 2 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        model.trackerListTask?.cancel()
        XCTAssertGreaterThanOrEqual(service.calls.filter { $0 == "refreshTrackerList" }.count, 2)
    }
}
