import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Power conditions scripted by a test.
final class ScriptedPower: PowerConditions, @unchecked Sendable {
    /// Guards `value`.
    private let lock: NSLock = NSLock()
    /// What `hold()` returns.
    private var value: PowerHold?

    /// Set what `hold()` returns.
    ///
    /// - Parameter hold: The reason to pause, or `nil` to run.
    func set(_ hold: PowerHold?) {
        lock.lock()
        value = hold
        lock.unlock()
    }

    /// See `PowerConditions.hold()`.
    ///
    /// - Returns: The scripted reason.
    func hold() -> PowerHold? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Background indexing for search by meaning: steps off the main thread,
/// the pause on battery, the RUNNING card and what the log records.
@MainActor
final class MeaningIndexTests: XCTestCase {
    /// The locale for counts.
    private let locale: Locale = Locale(identifier: "en_US")

    /// A model over a fake with no accounts and scripted power conditions.
    ///
    /// - Returns: The fake, the power script and the model.
    private func makeApp() -> (FakeMailService, ScriptedPower, AppModel) {
        let service: FakeMailService = FakeMailService()
        let power: ScriptedPower = ScriptedPower()
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "secret" }),
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, power: power)
        )
        return (service, power, model)
    }

    /// A round embeds one step off the main thread and shows what is left.
    func testARoundEmbedsAStepAndShowsProgress() async {
        let (service, _, model) = makeApp()
        service.setMeaningBacklog(remaining: 40, indexed: 100)
        let round: MeaningRound = await model.meaningIndexRound(stepSize: 16)
        XCTAssertEqual(round, .worked)
        XCTAssertEqual(service.embedSteps, [16])
        XCTAssertEqual(service.mainThreadCalls, 0)
        XCTAssertEqual(model.activity.meaning, MeaningProgress(done: 76, total: 100, hold: nil))
        XCTAssertEqual(
            model.activityOperations,
            [ActivityOperation(accountID: nil, accountName: nil, task: .meaning, done: 76, total: 100)])
    }

    /// When the backlog is done the card goes and a large pass is logged once, with no account.
    func testAFinishedPassIsLoggedAndTheCardGoes() async {
        let (service, _, model) = makeApp()
        service.setMeaningBacklog(remaining: 250, indexed: 1_000)
        let round1: MeaningRound = await model.meaningIndexRound(stepSize: 200)
        XCTAssertEqual(round1, .worked)
        XCTAssertNotNil(model.activity.meaning)
        let round2: MeaningRound = await model.meaningIndexRound(stepSize: 200)
        XCTAssertEqual(round2, .idle)
        XCTAssertNil(model.activity.meaning)
        XCTAssertTrue(model.activityOperations.isEmpty)
        XCTAssertEqual(model.activity.entries.map(\.text), ["Search by meaning is ready"])
        XCTAssertEqual(model.activity.entries.first?.result, "250 messages")
        XCTAssertNil(model.activity.entries.first?.accountID)
        let round3: MeaningRound = await model.meaningIndexRound(stepSize: 200)
        XCTAssertEqual(round3, .idle)
        XCTAssertEqual(model.activity.entries.count, 1, "an idle round logs nothing")
    }

    /// A few new messages are embedded without a log line.
    func testASmallPassIsNotLogged() async {
        let (service, _, model) = makeApp()
        service.setMeaningBacklog(remaining: 3, indexed: 1_000)
        let round4: MeaningRound = await model.meaningIndexRound(stepSize: 16)
        XCTAssertEqual(round4, .idle)
        XCTAssertTrue(model.activity.entries.isEmpty)
    }

    /// On battery nothing is embedded: the round only counts, and the card says why it waits.
    func testOnBatteryARoundOnlyCounts() async {
        let (service, power, model) = makeApp()
        service.setMeaningBacklog(remaining: 40, indexed: 100)
        power.set(.battery)
        let round5: MeaningRound = await model.meaningIndexRound(stepSize: 16)
        XCTAssertEqual(round5, .held(.battery))
        XCTAssertEqual(service.embedSteps, [0], "a step of zero messages embeds nothing")
        XCTAssertEqual(model.activity.meaning, MeaningProgress(done: 60, total: 100, hold: .battery))
        XCTAssertEqual(
            model.activityOperations.first?.counts(locale: locale), "Paused on battery · 40 remaining")

        power.set(nil)
        let round6: MeaningRound = await model.meaningIndexRound(stepSize: 16)
        XCTAssertEqual(round6, .worked)
        XCTAssertEqual(model.activityOperations.first?.counts(locale: locale), "76 indexed · 24 remaining")
    }

    /// With nothing left a held round shows no card.
    func testOnBatteryWithNothingLeftShowsNothing() async {
        let (_, power, model) = makeApp()
        power.set(.lowPower)
        let round7: MeaningRound = await model.meaningIndexRound(stepSize: 16)
        XCTAssertEqual(round7, .idle)
        XCTAssertNil(model.activity.meaning)
    }

    /// A step that embedded nothing although mail waits gave way to a search.
    func testAStepThatGaveWayToASearch() async {
        let (service, _, model) = makeApp()
        service.setMeaningBacklog(remaining: 40, indexed: 100)
        service.setEmbedYields(true)
        let round8: MeaningRound = await model.meaningIndexRound(stepSize: 16)
        XCTAssertEqual(round8, .yielded)
        XCTAssertEqual(model.activity.meaning, MeaningProgress(done: 60, total: 100, hold: nil))
    }

    /// A failure is logged with its reason, once while it repeats; the card goes.
    func testAFailureIsLoggedOnce() async {
        let (service, _, model) = makeApp()
        service.setMeaningBacklog(remaining: 40, indexed: 100)
        service.setEmbedError(RimuError.Storage(message: "could not load the model"))
        let first: MeaningRound = await model.meaningIndexRound(stepSize: 16)
        let second: MeaningRound = await model.meaningIndexRound(stepSize: 16)
        XCTAssertEqual([first, second], [.failed, .failed])
        XCTAssertEqual(model.activity.entries.map(\.text), ["Couldn't prepare search by meaning"])
        XCTAssertEqual(model.activity.entries.first?.status, .error)
        XCTAssertEqual(model.activity.entries.first?.detail?.message, "could not load the model")
        XCTAssertNil(model.activity.entries.first?.accountID)
        XCTAssertNil(model.activity.meaning)

        service.setEmbedError(nil)
        let third: MeaningRound = await model.meaningIndexRound(stepSize: 16)
        XCTAssertEqual(third, .worked)
        XCTAssertNotNil(model.activity.meaning)
    }

    /// The loop keeps stepping until the backlog is done.
    func testTheLoopWorksThroughTheBacklog() async throws {
        let (service, _, model) = makeApp()
        service.setMeaningBacklog(remaining: 100, indexed: 100)
        model.startMeaningIndexing(
            pauses: MeaningPauses(worked: .zero, yielded: .zero, idle: .seconds(60), held: .zero, failed: .zero))
        let deadline: Date = Date().addingTimeInterval(5)
        while service.meaningRemaining > 0 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        model.meaningTask?.cancel()
        XCTAssertEqual(service.meaningRemaining, 0)
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// Every round outcome has a pause, and working is the shortest.
    func testPauses() {
        let pauses: MeaningPauses = .standard
        for round: MeaningRound in [.worked, .yielded, .idle, .failed] + PowerHold.allCases.map(MeaningRound.held) {
            XCTAssertGreaterThanOrEqual(pauses.after(round), pauses.after(.worked), "\(round)")
        }
        XCTAssertLessThan(pauses.after(.worked), .seconds(1))
        XCTAssertGreaterThanOrEqual(pauses.after(.failed), .seconds(60))
    }

    /// The card's wording, for each reason to wait.
    func testWording() {
        XCTAssertEqual(ActivityTask.meaning.title, "Preparing search by meaning")
        for hold in PowerHold.allCases {
            let operation: ActivityOperation = MeaningProgress(done: 1_000, total: 3_500, hold: hold).operation
            XCTAssertEqual(operation.counts(locale: locale), "\(hold.text) · 2,500 remaining")
            XCTAssertEqual(operation.fraction, 1_000 / 3_500, accuracy: 0.0001)
        }
        XCTAssertEqual(PowerHold.battery.text, "Paused on battery")
        XCTAssertEqual(PowerHold.lowPower.text, "Paused in Low Power Mode")
        XCTAssertEqual(PowerHold.heat.text, "Paused while the Mac is hot")
        let running: ActivityOperation = MeaningProgress(done: 1_000, total: 3_500, hold: nil).operation
        XCTAssertEqual(running.counts(locale: locale), "1,000 indexed · 2,500 remaining")
        XCTAssertEqual(
            ActivityFormat.plainText(operations: [running], sections: [], locale: locale),
            "RUNNING\nPreparing search by meaning  1,000 indexed · 2,500 remaining\n")
    }

    /// The system's conditions map to a reason to pause; plugged in and cool means run.
    func testSystemConditionsDecideThePause() {
        XCTAssertNil(SystemPowerConditions.hold(onBattery: false, lowPowerMode: false, thermalState: .nominal))
        XCTAssertNil(SystemPowerConditions.hold(onBattery: false, lowPowerMode: false, thermalState: .fair))
        XCTAssertEqual(SystemPowerConditions.hold(onBattery: true, lowPowerMode: false, thermalState: .nominal), .battery)
        XCTAssertEqual(SystemPowerConditions.hold(onBattery: true, lowPowerMode: true, thermalState: .nominal), .lowPower)
        XCTAssertEqual(SystemPowerConditions.hold(onBattery: false, lowPowerMode: false, thermalState: .serious), .heat)
        XCTAssertEqual(SystemPowerConditions.hold(onBattery: true, lowPowerMode: true, thermalState: .critical), .heat)
    }
}
