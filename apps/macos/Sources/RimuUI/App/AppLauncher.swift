import Foundation
import Observation
import RimuCore

/// Opens the core for the app and hands out the main window model. When the
/// core cannot be opened for a reason the user can do something about, it
/// holds the `StartProblem` that the recovery window shows, and runs that
/// window's button (`restore()`, `retry()`).
@MainActor
@Observable
public final class AppLauncher {
    /// Where launching stands.
    public enum State {
        /// The core is opening.
        case opening
        /// The core is open.
        case ready(AppModel)
        /// The core could not be opened; the recovery window says what to do.
        case problem(StartProblem)
        /// The core could not be opened, with the reason.
        case failed(String)
    }

    /// Where launching stands.
    public private(set) var state: State = .opening
    /// Whether the recovery window's action runs.
    public private(set) var isWorking: Bool = false
    /// Why the last restore did not happen, in a few words.
    public private(set) var restoreFailure: String?
    /// Receives mail when the Mac wakes from sleep, once the core is open.
    @ObservationIgnored private var wakeObserver: WakeObserver?
    /// Whether `launch()` already ran.
    @ObservationIgnored private var hasLaunched: Bool = false
    /// The data directory, once resolved.
    @ObservationIgnored private var directory: DataDirectory?
    /// What launching asks of the core and the system.
    @ObservationIgnored private let steps: LaunchSteps

    /// Create a launcher over the real core and data directory.
    public convenience init() {
        self.init(steps: .live)
    }

    /// Create a launcher.
    ///
    /// - Parameter steps: What launching asks of the core and the system.
    init(steps: LaunchSteps) {
        self.steps = steps
    }

    /// The main window model once the core is open.
    public var model: AppModel? {
        switch state {
        case .ready(let model):
            return model
        case .opening, .problem, .failed:
            return nil
        }
    }

    /// What the recovery window shows, if the core could not be opened.
    public var problem: StartProblem? {
        switch state {
        case .problem(let problem):
            return problem
        case .opening, .ready, .failed:
            return nil
        }
    }

    /// Open the core in the data directory (off the main thread) and start the
    /// window model. Runs once; later calls do nothing.
    public func launch() async {
        guard !hasLaunched else {
            return
        }
        hasLaunched = true
        if let sample = RecoverySnapshotSample.State.requested() {
            // Development snapshots only: nothing is opened.
            state = .problem(sample.problem)
            isWorking = sample == .restoring
            restoreFailure = sample == .failed ? BackupFailure.NoPermission(message: "").reason : nil
            return
        }
        switch await steps.prepare() {
        case .blocked(let reason):
            state = .failed(reason)
        case .directory(let directory):
            self.directory = directory
            await open(directory)
        }
    }

    /// "Try Again": open the core once more.
    public func retry() async {
        guard problem != nil, !isWorking, let directory else {
            return
        }
        isWorking = true
        await open(directory)
    }

    /// "Restore": replace the damaged database, then open the core. The
    /// window stays, with the reason, when that fails; an interrupted
    /// restore goes on where it stopped when it is started again.
    public func restore() async {
        guard case .damaged = problem, !isWorking, let directory else {
            return
        }
        isWorking = true
        restoreFailure = nil
        let recover: @Sendable (URL) throws -> RecoveryResult = steps.recover
        do {
            let result: RecoveryResult = try await Background.run { try recover(directory.url) }
            await open(
                directory, heldMessages: Int(result.salvaged.outbox + (result.fromBackup?.outbox ?? 0)),
                loss: BackupText.lossBanner(
                    for: result.lost, accounts: result.withoutAccount, hasBackup: result.fromBackup != nil))
        } catch {
            await restoreFailed(error, in: directory)
        }
    }

    /// Say why the database was not replaced.
    ///
    /// - Parameters:
    ///   - error: What the recovery threw.
    ///   - directory: The data directory.
    private func restoreFailed(_ error: Error, in directory: DataDirectory) async {
        switch error as? BackupFailure {
        case .NotDamaged:
            // It is in order after all.
            await open(directory)
        case .DiskFull:
            isWorking = false
            state = .problem(.diskFull)
        case .NewerVersion:
            isWorking = false
            state = .problem(.newerVersion)
        case .NotABackup, .BackupTooNew, .BackupDamaged, .TooLarge, .NothingToBackUp, .DatabaseDamaged, .NoPermission, .InUse,
            .Storage, nil:
            isWorking = false
            let reason: String = BackupFailure.reason(of: error)
            restoreFailure = reason
            Announcer.say(reason)
        }
    }

    /// Open the core and start the window model, or say why it cannot be opened.
    ///
    /// - Parameters:
    ///   - directory: The data directory.
    ///   - heldMessages: How many messages a recovery just put into the Outbox.
    ///   - loss: The banner about what that recovery could not put back.
    private func open(_ directory: DataDirectory, heldMessages: Int = 0, loss: BannerContent? = nil) async {
        let openCore: @Sendable (URL) throws -> MailService = steps.open
        let service: MailService
        do {
            service = try await Background.run { try openCore(directory.url) }
        } catch {
            state = await failedState(error, in: directory)
            isWorking = false
            return
        }
        let model: AppModel = steps.makeModel(service, directory)
        model.backup.heldMessages = heldMessages
        model.backup.recoveryLoss = loss
        isWorking = false
        restoreFailure = nil
        state = .ready(model)
        await start(model)
    }

    /// What to show for a core that could not be opened.
    ///
    /// - Parameters:
    ///   - error: What opening threw.
    ///   - directory: The data directory.
    /// - Returns: The problem with a window of its own, else the reason as text.
    private func failedState(_ error: Error, in directory: DataDirectory) async -> State {
        let detail: String
        switch error as? OpenError {
        case .Damaged:
            let newestBackup: @Sendable (URL) -> Date? = steps.newestBackup
            return .problem(.damaged(backup: await Background.value { newestBackup(directory.url) }))
        case .NewerVersion:
            return .problem(.newerVersion)
        case .DiskFull:
            return .problem(.diskFull)
        case .NoPermission(let message), .InUse(let message), .Other(let message):
            detail = message
        case nil:
            detail = ErrorText.describe(error)
        }
        return .failed("Could not open \(directory.url.path): \(detail)")
    }

    /// Connect the window model to the system's events and start it.
    ///
    /// - Parameter model: The window model.
    private func start(_ model: AppModel) async {
        RimuAppDelegate.quitWork = model.quitWork(timeout: RimuAppDelegate.quitTimeout)
        RimuAppDelegate.openSpotlightItem = { [weak model] identifier in
            model?.startOpeningSpotlightItem(identifier)
        }
        RimuAppDelegate.openMessageFile = { [weak model] url in
            Task { await model?.openMessageFile(url) }
        }
        RimuAppDelegate.openMailtoLink = { [weak model] link in
            model?.compose(mailto: link)
        }
        // What was connected before the sleep is usually dead after it: check everything at once.
        wakeObserver = WakeObserver { [weak model] in
            Task { await model?.receiveMail() }
        }
        await steps.start(model)
        // Links that arrived before the accounts were read.
        model.openPendingMailtoLinks()
    }
}
