import XCTest

@testable import RimuUI

/// An updater that records what the model asks of it.
@MainActor
final class FakeUpdateService: UpdateService {
    /// Whether a check can be started.
    var canCheck: Bool = true
    /// When the feed was last read.
    var lastChecked: Date?
    /// Whether updates install without asking.
    var updatesAutomatically: Bool = true
    /// The model's callback.
    var onChange: (@MainActor () -> Void)?
    /// How many checks were asked for.
    var checks: Int = 0

    /// Count the check.
    func check() {
        checks += 1
    }
}

/// The updates model and the rule for when the app may update itself.
@MainActor
final class UpdatesModelTests: XCTestCase {
    /// A packaged bundle's location.
    private let app: URL = URL(fileURLWithPath: "/Applications/Rimu.app")
    /// An Info.plist with a feed and a key.
    private let info: [String: Any] = ["SUFeedURL": "https://rimu.email/appcast.xml", "SUPublicEDKey": "abc="]

    /// Only a packaged app with a feed and a key updates itself.
    func testOnlyAPackagedAppWithAFeedAndAKeyIsConfigured() {
        XCTAssertTrue(UpdateFeed.isConfigured(info: info, bundleURL: app, environment: [:]))
        let debug: URL = URL(fileURLWithPath: "/Users/me/rimu/.build/debug")
        XCTAssertFalse(UpdateFeed.isConfigured(info: info, bundleURL: debug, environment: [:]))
        XCTAssertFalse(UpdateFeed.isConfigured(info: ["SUFeedURL": "https://rimu.email/appcast.xml"], bundleURL: app, environment: [:]))
        XCTAssertFalse(
            UpdateFeed.isConfigured(info: ["SUFeedURL": "https://rimu.email/appcast.xml", "SUPublicEDKey": ""], bundleURL: app, environment: [:]))
        XCTAssertFalse(UpdateFeed.isConfigured(info: ["SUPublicEDKey": "abc="], bundleURL: app, environment: [:]))
        XCTAssertFalse(UpdateFeed.isConfigured(info: info, bundleURL: app, environment: ["RIMU_SNAPSHOT_DIR": "/tmp/x"]))
    }

    /// The version row names the version, the build and the last check.
    func testTheVersionLineNamesTheVersionTheBuildAndTheLastCheck() throws {
        let service: FakeUpdateService = FakeUpdateService()
        let model: UpdatesModel = UpdatesModel(service: service, version: "1.0", build: "160")
        XCTAssertEqual(model.versionLine(), "Rimu 1.0 (160)")

        let locale: Locale = Locale(identifier: "en_GB")
        let today: Date = try XCTUnwrap(Calendar.current.date(bySettingHour: 14, minute: 5, second: 0, of: Date()))
        service.lastChecked = today
        service.onChange?()
        XCTAssertEqual(model.versionLine(locale: locale), "Rimu 1.0 (160) · Last checked today at 14:05")

        let earlier: DateComponents = DateComponents(year: 2023, month: 11, day: 14, hour: 9, minute: 30)
        service.lastChecked = try XCTUnwrap(Calendar.current.date(from: earlier))
        service.onChange?()
        XCTAssertTrue(model.versionLine(locale: locale).hasPrefix("Rimu 1.0 (160) · Last checked 14 Nov 2023"))
    }

    /// The model passes the switch and the check on, and follows the updater.
    func testTheSwitchAndTheCheckReachTheUpdater() {
        let service: FakeUpdateService = FakeUpdateService()
        let model: UpdatesModel = UpdatesModel(service: service, version: "1.0", build: "160")
        XCTAssertTrue(model.isAvailable && model.canCheck && model.updatesAutomatically)

        model.setUpdatesAutomatically(false)
        XCTAssertFalse(service.updatesAutomatically)
        XCTAssertFalse(model.updatesAutomatically)

        model.check()
        XCTAssertEqual(service.checks, 1)

        service.canCheck = false
        service.onChange?()
        XCTAssertFalse(model.canCheck)
    }

    /// A run without an updater checks nothing and shows what it knows.
    func testWithoutAnUpdaterNothingIsChecked() {
        let model: UpdatesModel = UpdatesModel(service: nil, version: nil, build: nil)
        XCTAssertFalse(model.isAvailable)
        XCTAssertFalse(model.canCheck)
        model.check()
        model.setUpdatesAutomatically(false)
        XCTAssertTrue(model.updatesAutomatically)
        XCTAssertEqual(model.versionLine(), "Rimu")
    }

    /// The tests themselves run without an updater.
    func testTheSharedModelOfATestRunHasNoUpdater() {
        XCTAssertFalse(UpdatesModel.shared.isAvailable)
    }
}
