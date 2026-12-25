import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Settings › Remote content's "Update the tracker list automatically" row
/// (Figma 121:9449, 201:24170): its caption and the facts behind it.
@MainActor
final class TrackerListSettingsTests: XCTestCase {
    /// A UTC Gregorian calendar, so the dates do not depend on the machine.
    private var calendar: Calendar {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }

    /// 2026-12-01 12:00 UTC.
    private let now: Date = Date(timeIntervalSince1970: 1_796_126_400)

    /// List facts updated at a time, with or without a failed check.
    ///
    /// - Parameters:
    ///   - updatedAt: When the list was updated.
    ///   - failed: Whether the last check failed.
    /// - Returns: The facts.
    private func info(updatedAt: Date, failed: Bool = false) -> TrackerListInfo {
        TrackerListInfo(
            entries: 1204, patterns: 3000, revision: 1, source: .downloaded,
            updatedAt: Int64(updatedAt.timeIntervalSince1970), checkedAt: nil,
            lastFailure: failed ? TrackerListFailure(at: Int64(now.timeIntervalSince1970), reason: "HTTP 500") : nil)
    }

    /// The caption for facts and the setting.
    ///
    /// - Parameters:
    ///   - info: The facts.
    ///   - on: Whether automatic updates are on.
    /// - Returns: The caption.
    private func caption(_ info: TrackerListInfo, on: Bool = true) -> TrackerListCaption {
        TrackerListText.caption(
            info, updatesAutomatically: on, now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
    }

    /// "Updated <date>", in the Accounts pane's wording.
    func testUpdatedCaption() {
        let nov30: Date = now.addingTimeInterval(-2 * 24 * 3600)
        XCTAssertEqual(caption(info(updatedAt: nov30)), TrackerListCaption(text: "Updated Nov 29", isFailure: false))
        XCTAssertEqual(caption(info(updatedAt: now.addingTimeInterval(-30 * 3600))).text, "Updated yesterday")
        XCTAssertEqual(caption(info(updatedAt: now.addingTimeInterval(-3 * 3600))).text, "Updated 3 h ago")
        XCTAssertEqual(caption(info(updatedAt: now.addingTimeInterval(-5 * 60))).text, "Updated 5 min ago")
        XCTAssertEqual(caption(info(updatedAt: now)).text, "Updated just now")
    }

    /// After a failure: "Couldn't update · last updated <date>" in danger; with
    /// the toggle off the caption stays "Updated <date>".
    func testFailureCaption() {
        let nov28: Date = now.addingTimeInterval(-3 * 24 * 3600)
        XCTAssertEqual(
            caption(info(updatedAt: nov28, failed: true)),
            TrackerListCaption(text: "Couldn't update · last updated Nov 28", isFailure: true))
        XCTAssertEqual(
            caption(info(updatedAt: nov28, failed: true), on: false),
            TrackerListCaption(text: "Updated Nov 28", isFailure: false))
        XCTAssertEqual(caption(info(updatedAt: nov28), on: false).text, "Updated Nov 28")
    }

    /// Without an update address: "Built in" with the list's own date (midnight
    /// UTC, the same day everywhere) for the app's list, "Updated" for a downloaded one.
    func testFixedCaption() {
        var newYork: Calendar = Calendar(identifier: .gregorian)
        newYork.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        // 2026-11-30 00:00 UTC.
        var list: TrackerListInfo = info(updatedAt: Date(timeIntervalSince1970: 1_795_996_800))
        list.source = .bundled
        for calendar: Calendar in [calendar, newYork] {
            XCTAssertEqual(
                TrackerListText.fixedCaption(list, now: now, calendar: calendar, locale: Locale(identifier: "en_US")),
                "Built in · Nov 30")
            XCTAssertEqual(
                TrackerListText.fixedCaption(list, now: now, calendar: calendar, locale: Locale(identifier: "en_GB")),
                "Built in · 30 Nov")
        }
        XCTAssertEqual(
            TrackerListText.fixedCaption(
                info(updatedAt: now.addingTimeInterval(-3 * 3600), failed: true), now: now, calendar: calendar,
                locale: Locale(identifier: "en_US")),
            "Updated 3 h ago")
    }

    /// Only a check tells whether the list has an update address: unknown
    /// before one and while updates are off, then as the core answered.
    func testChecksTellWhetherThereIsAnAddress() async {
        let service: FakeMailService = FakeMailService()
        let model: AppModel = makeModel(service)
        XCTAssertNil(model.trackerListHasAddress)
        model.privacy.updatesTrackerListAutomatically = false
        await model.refreshTrackerList()
        XCTAssertNil(model.trackerListHasAddress, "nothing is asked while updates are off")
        XCTAssertFalse(service.calls.contains("refreshTrackerList"))
        model.privacy.updatesTrackerListAutomatically = true
        await model.refreshTrackerList()
        XCTAssertEqual(model.trackerListHasAddress, false)
        let configured: [TrackerListRefresh] = [
            .notDue(checkedAt: 1), .updated(vendors: 1, patterns: 1, revision: 2), .unchanged(revision: 2),
            .failed(reason: "HTTP 500"),
        ]
        for outcome: TrackerListRefresh in configured {
            service.setTrackerListRefreshes([outcome])
            await model.refreshTrackerList()
            XCTAssertEqual(model.trackerListHasAddress, true, "\(outcome)")
        }
    }

    /// A model over a fake service, with its own preferences.
    ///
    /// - Parameter service: The service.
    /// - Returns: The model.
    private func makeModel(_ service: FakeMailService) -> AppModel {
        AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {})
        )
    }

    /// The model reads the facts on demand and again after each check.
    func testModelReadsTheFacts() async {
        let model: AppModel = makeModel(FakeMailService())
        XCTAssertNil(model.trackerList)
        await model.loadTrackerListInfo()
        XCTAssertEqual(model.trackerList?.entries, 20)
        model.trackerList = nil
        await model.refreshTrackerList()
        XCTAssertEqual(model.trackerList?.entries, 20, "read again after a check")
    }
}
