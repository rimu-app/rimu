import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Search by meaning as the user's choice: the setting, the onboarding
/// step, the model download in the background round, and what Settings and
/// Activity show.
@MainActor
final class SearchByMeaningTests: XCTestCase {
    /// A model over a fake with no accounts, preferences in memory and a
    /// keychain that accepts everything.
    ///
    /// - Returns: The fake and the model.
    private func makeApp() -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        let secrets: SecretStore = SecretStore(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
            writer: { _, _, _ in },
            keychain: { _, _ in "secret" }
        )
        let model: AppModel = AppModel(
            service: service,
            secrets: secrets,
            searchDebounce: .zero,
            undo: UndoModel(window: .seconds(60)),
            environment: AppEnvironment(
                preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
                isAppActive: { false }, activateApp: {}, power: ScriptedPower())
        )
        return (service, model)
    }

    /// Let main-actor tasks queued by background progress run.
    private func drainMainActor() async {
        for _ in 0..<5 {
            await Task.yield()
        }
    }

    // MARK: The setting

    /// The choice is unset at first and kept once made.
    func testTheChoiceIsStored() {
        let store: MemoryPreferences = MemoryPreferences()
        XCTAssertNil(GeneralSettings(store: store).searchByMeaning)
        GeneralSettings(store: store).searchByMeaning = true
        XCTAssertEqual(GeneralSettings(store: store).searchByMeaning, true)
        GeneralSettings(store: store).searchByMeaning = false
        XCTAssertEqual(GeneralSettings(store: store).searchByMeaning, false)
    }

    // MARK: The background round

    /// An install that already has the model counts as "on" and is switched on.
    func testAnInstallWithTheModelIsTakenAsOn() async {
        let (service, model) = makeApp()
        let round: SearchModelRound = await model.searchModelRound()
        XCTAssertEqual(round, .ready)
        XCTAssertEqual(model.general.searchByMeaning, true)
        XCTAssertTrue(service.searchByMeaning())
        XCTAssertEqual(service.searchModelDownloads, 0)
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// Without a choice and without the model nothing is downloaded or indexed.
    func testNothingHappensBeforeTheUserChose() async {
        let (service, model) = makeApp()
        service.setSearchModelOnDisk(false)
        service.setMeaningBacklog(remaining: 40, indexed: 100)
        let round: MeaningRound = await model.meaningIndexRound()
        XCTAssertEqual(round, .idle)
        XCTAssertNil(model.general.searchByMeaning)
        XCTAssertEqual(service.searchModelDownloads, 0)
        XCTAssertEqual(service.embedSteps, [])
        XCTAssertNil(model.activity.searchModel)
    }

    /// Once the user agreed the model downloads, the core is switched on
    /// and the download is logged.
    func testAgreeingDownloadsTheModelAndSwitchesOn() async {
        let (service, model) = makeApp()
        service.setSearchModelOnDisk(false)
        service.setSearchModelDownload(steps: [0, 198_000_000, FakeMailService.searchModelBytes])
        model.general.searchByMeaning = true

        let round: SearchModelRound = await model.searchModelRound()

        XCTAssertEqual(round, .ready)
        XCTAssertEqual(service.searchModelDownloads, 1)
        XCTAssertTrue(service.searchByMeaning())
        XCTAssertNil(model.activity.searchModel, "the card goes once the model is there")
        XCTAssertEqual(model.activity.entries.first?.text, "Downloaded the search model")
        XCTAssertEqual(model.activity.entries.first?.result, "487 MB")
        XCTAssertEqual(service.mainThreadCalls, 0)
        await drainMainActor()
        XCTAssertNil(model.activity.searchModel, "late progress does not bring the card back")
    }

    /// While it downloads, Activity and the switch's caption show the bytes.
    func testProgressShowsWhileDownloading() async {
        let (service, model) = makeApp()
        service.setSearchModelOnDisk(false)
        let gate: DispatchSemaphore = DispatchSemaphore(value: 0)
        service.setSearchModelDownload(steps: [198_400_000], gate: gate)
        model.general.searchByMeaning = true

        let running: Task<SearchModelRound, Never> = Task { await model.searchModelRound() }
        for _ in 0..<200 where model.activity.searchModel != .downloading(done: 198_400_000, total: 487_000_000) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(model.activity.searchModel, .downloading(done: 198_400_000, total: 487_000_000))
        XCTAssertEqual(
            model.activityOperations,
            [ActivityOperation(accountID: nil, accountName: nil, task: .searchModel, done: 198_400_000, total: 487_000_000)])
        XCTAssertEqual(model.activityOperations.first?.counts(), "198 MB of 487 MB")
        XCTAssertEqual(SearchModelText.caption(model.activity.searchModel), "Downloading model · 198 MB of 487 MB")

        gate.signal()
        let round: SearchModelRound = await running.value
        XCTAssertEqual(round, .ready)
        XCTAssertEqual(model.activityOperations, [])
    }

    /// A failed download shows and logs the failure; "Retry" downloads again.
    func testAFailedDownloadCanBeRetried() async {
        let (service, model) = makeApp()
        service.setSearchModelOnDisk(false)
        service.setSearchModelDownload(steps: [], error: RimuError.Network(message: "request failed: timed out"))
        model.general.searchByMeaning = true

        let failed: MeaningRound = await model.meaningIndexRound()
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(model.activity.searchModel, .failed)
        XCTAssertEqual(SearchModelText.caption(model.activity.searchModel), "Couldn't download the model")
        XCTAssertEqual(model.activity.entries.first?.text, "Couldn't download the search model")
        XCTAssertEqual(model.activity.entries.first?.detail?.message, "request failed: timed out")
        XCTAssertFalse(service.searchByMeaning())
        XCTAssertEqual(model.activityOperations, [], "a failure is not a running operation")

        service.setSearchModelDownload(steps: [])
        model.retrySearchModelDownload()
        XCTAssertNil(model.activity.searchModel)
        model.meaningTask?.cancel()
        let again: SearchModelRound = await model.searchModelRound()
        XCTAssertEqual(again, .ready)
        XCTAssertTrue(service.searchByMeaning())
    }

    /// A download still winding down is waited for, not reported as a failure.
    func testADownloadStillRunningIsNotAFailure() async {
        let (service, model) = makeApp()
        service.setSearchModelOnDisk(false)
        service.setSearchModelDownload(steps: [], error: RimuError.Invalid(message: "already downloading"))
        model.general.searchByMeaning = true
        let round: MeaningRound = await model.meaningIndexRound()
        XCTAssertEqual(round, .yielded)
        XCTAssertNotEqual(model.activity.searchModel, .failed)
        XCTAssertTrue(model.activity.entries.isEmpty)
    }

    /// Switching off stops a download, switches the core off and indexes nothing more.
    func testSwitchingOffStopsEverything() async {
        let (service, model) = makeApp()
        service.setMeaningBacklog(remaining: 40, indexed: 100)
        _ = await model.meaningIndexRound(stepSize: 16)
        XCTAssertTrue(service.searchByMeaning())
        XCTAssertEqual(service.embedSteps, [16])

        model.setSearchByMeaning(false)
        model.meaningTask?.cancel()
        XCTAssertEqual(model.general.searchByMeaning, false)
        XCTAssertNil(model.activity.meaning)
        let round: MeaningRound = await model.meaningIndexRound(stepSize: 16)
        XCTAssertEqual(round, .idle)
        XCTAssertFalse(service.searchByMeaning())
        XCTAssertEqual(service.embedSteps, [16], "nothing more is indexed")
        XCTAssertTrue(service.calls.contains("stopSearchModelDownload"))
    }

    /// Switching off during a download ends it without a failure.
    func testSwitchingOffDuringADownload() async {
        let (service, model) = makeApp()
        service.setSearchModelOnDisk(false)
        let gate: DispatchSemaphore = DispatchSemaphore(value: 0)
        service.setSearchModelDownload(steps: [1_000_000], gate: gate)
        model.general.searchByMeaning = true
        let running: Task<SearchModelRound, Never> = Task { await model.searchModelRound() }
        for _ in 0..<200 where service.searchModelDownloads == 0 {
            try? await Task.sleep(for: .milliseconds(5))
        }

        model.setSearchByMeaning(false)
        model.meaningTask?.cancel()
        let round: SearchModelRound = await running.value

        XCTAssertEqual(round, .off)
        XCTAssertNil(model.activity.searchModel)
        XCTAssertTrue(model.activity.entries.isEmpty)
        XCTAssertFalse(service.searchByMeaning())
    }

    // MARK: Onboarding

    /// The step is offered only while undecided and without the model.
    func testTheStepIsOfferedOnlyWhileUndecided() async {
        let (service, model) = makeApp()
        var offered: Bool = await model.shouldOfferSearchByMeaning()
        XCTAssertFalse(offered, "the model is already on disk")
        service.setSearchModelOnDisk(false)
        offered = await model.shouldOfferSearchByMeaning()
        XCTAssertTrue(offered)
        model.general.searchByMeaning = false
        offered = await model.shouldOfferSearchByMeaning()
        XCTAssertFalse(offered, "already answered")
    }

    /// Add an account through onboarding.
    ///
    /// - Parameter model: The window model.
    /// - Returns: The onboarding model after `connect()`.
    private func addAccount(_ model: AppModel) async throws -> OnboardingModel {
        model.beginOnboarding()
        let onboarding: OnboardingModel = try XCTUnwrap(model.onboarding)
        onboarding.choose(.other)
        onboarding.name = "Gleb"
        onboarding.setEmail("gleb@example.org")
        await onboarding.guessTask?.value
        await onboarding.hostingTask?.value
        onboarding.password = "s3cret-pass"
        let id: Int64? = await onboarding.connect()
        XCTAssertNotNil(id)
        return onboarding
    }

    /// After the account is added the step shows, and "Turn on" records the
    /// choice and lets the window close.
    func testTurnOnFromTheOnboardingStep() async throws {
        let (service, model) = makeApp()
        service.setSearchModelOnDisk(false)
        let onboarding: OnboardingModel = try await addAccount(model)
        XCTAssertEqual(onboarding.step, .meaning)
        XCTAssertFalse(onboarding.isFinished, "the window stays for the answer")

        onboarding.chooseSearchByMeaning(true)
        model.meaningTask?.cancel()
        XCTAssertTrue(onboarding.isFinished)
        XCTAssertEqual(model.general.searchByMeaning, true)
        XCTAssertNotNil(model.meaningTask, "the background loop starts, and with it the download")
    }

    /// "Not now" records a no; nothing is downloaded and the step does not come back.
    func testNotNowFromTheOnboardingStep() async throws {
        let (service, model) = makeApp()
        service.setSearchModelOnDisk(false)
        let onboarding: OnboardingModel = try await addAccount(model)
        onboarding.chooseSearchByMeaning(false)
        model.meaningTask?.cancel()
        XCTAssertTrue(onboarding.isFinished)
        XCTAssertEqual(model.general.searchByMeaning, false)
        let round: SearchModelRound = await model.searchModelRound()
        XCTAssertEqual(round, .off)
        XCTAssertEqual(service.searchModelDownloads, 0)
        let offered: Bool = await model.shouldOfferSearchByMeaning()
        XCTAssertFalse(offered)
    }

    /// With the model already there (or the choice made) the window closes at once.
    func testNoStepWhenThereIsNothingToAsk() async throws {
        let (_, model) = makeApp()
        let onboarding: OnboardingModel = try await addAccount(model)
        XCTAssertNotEqual(onboarding.step, .meaning)
        XCTAssertTrue(onboarding.isFinished)
    }

    // MARK: Wording

    /// Sizes are whole decimal megabytes; the caption follows the state.
    func testWording() {
        XCTAssertEqual(SearchModelText.megabytes(487_352_505), "487 MB")
        XCTAssertEqual(SearchModelText.counts(done: 198_900_000, total: 487_352_505), "198 MB of 487 MB")
        XCTAssertEqual(SearchModelText.counts(done: 500_000_000, total: 487_352_505), "487 MB of 487 MB")
        XCTAssertEqual(
            SearchModelText.note(total: 487_352_505), "Runs on this Mac. Downloads a 487 MB model in the background.")
        XCTAssertNil(SearchModelText.caption(nil))
        XCTAssertNil(SearchModelState.failed.operation)
    }

    /// Every running task has a title and a count wording.
    func testEveryActivityTaskHasItsWording() {
        for task in ActivityTask.allCases {
            XCTAssertFalse(task.title.isEmpty)
            let operation: ActivityOperation = ActivityOperation(
                accountID: nil, accountName: nil, task: task, done: 1_000_000, total: 3_000_000)
            XCTAssertFalse(operation.counts(locale: Locale(identifier: "en_US")).isEmpty)
        }
    }

    /// The throttle lets the first report, one per step, and the last through.
    func testProgressIsThrottled() {
        let throttle: SearchModelProgressThrottle = SearchModelProgressThrottle(step: 1_000_000)
        let passed: [UInt64] = [0, 256_000, 512_000, 1_000_000, 1_200_000, 2_100_000, 2_500_000, 3_000_000].filter {
            throttle.shouldReport(done: $0, total: 3_000_000)
        }
        XCTAssertEqual(passed, [0, 1_000_000, 2_100_000, 3_000_000])
    }
}
