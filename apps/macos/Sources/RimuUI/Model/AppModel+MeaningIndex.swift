import Foundation
import RimuCore

/// Indexing mail for search by meaning in the background: the core embeds a
/// few of the newest messages per step and saves them, so the work survives
/// quitting and continues at the next launch. The app only paces it: one
/// step at a time on a low-priority thread (the model runs on that thread,
/// on one core), a pause while the Mac is on battery, in Low Power Mode or
/// hot, and progress for the Activity window. Searches go first: the core
/// stops a step when one starts. Each round first looks after the user's
/// choice and the model (`searchModelRound`).
extension AppModel {
    /// Messages per step: under a second of work, so pauses take effect quickly.
    static let meaningStepSize: UInt32 = 16
    /// A finished pass is logged when it indexed at least this many messages
    /// (a few new messages after each sync are not worth a line).
    static let meaningLogThreshold: UInt64 = 100

    /// Run one round: with search by meaning on and its model on disk
    /// (downloaded first when wanted), count what waits and, unless the
    /// Mac's power conditions say to wait, index one step of it off the main
    /// thread.
    /// Updates the RUNNING card and logs a finished pass or a failure.
    ///
    /// - Parameter stepSize: The most messages to index in this round.
    /// - Returns: How the round ended, which decides the pause before the next.
    @discardableResult
    func meaningIndexRound(stepSize: UInt32 = AppModel.meaningStepSize) async -> MeaningRound {
        // First the user's choice and the model: nothing is indexed while
        // search by meaning is off or its model is still downloading.
        switch await searchModelRound() {
        case .ready:
            break
        case .off:
            activity.meaning = nil
            return .idle
        case .busy:
            return .yielded
        case .failed:
            return .failed
        }
        let service: MailService = self.service
        let hold: PowerHold? = environment.power.hold()
        // A step of zero messages only counts; it does not load the model.
        let size: UInt32 = hold == nil ? stepSize : 0
        let progress: EmbedProgress
        do {
            progress = try await Background.run(qos: .utility) { try service.embedStep(maxMessages: size) }
        } catch {
            activity.meaning = nil
            // The log keeps a repeating error to one row.
            activity.record(ActivityEvents.meaningFailed(reason: ErrorText.describe(error), now: Date()))
            return .failed
        }
        meaningPassCount += progress.embedded
        guard progress.remaining > 0 else {
            activity.meaning = nil
            if meaningPassCount >= Self.meaningLogThreshold {
                activity.record(ActivityEvents.meaningIndexed(messages: meaningPassCount, now: Date()))
            }
            meaningPassCount = 0
            return .idle
        }
        let done: UInt64 = progress.indexed > progress.remaining ? progress.indexed - progress.remaining : 0
        activity.meaning = MeaningProgress(done: done, total: progress.indexed, hold: hold)
        if let hold {
            return .held(hold)
        }
        return progress.embedded == 0 ? .yielded : .worked
    }

    /// Index in the background from now on, replacing an earlier loop: round
    /// after round, resting between them as `pauses` says. Runs until
    /// cancelled; when nothing waits it looks again after the idle pause, so
    /// new mail is picked up.
    ///
    /// - Parameter pauses: The rest after each kind of round.
    func startMeaningIndexing(pauses: MeaningPauses = .standard) {
        meaningTask?.cancel()
        guard environment.startsServices else {
            return
        }
        meaningTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let round = await self?.meaningIndexRound() else {
                    return
                }
                do {
                    try await Task.sleep(for: pauses.after(round))
                } catch {
                    return
                }
            }
        }
    }
}
