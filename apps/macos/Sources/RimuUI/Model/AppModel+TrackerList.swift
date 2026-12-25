import Foundation
import RimuCore

/// Keeping the core's known-tracker list current: a check at launch and
/// then once a day, while `PrivacySettings.updatesTrackerListAutomatically`
/// is on. The core decides whether a check is due and does the network work;
/// the app only schedules it, logs what changed and keeps the list's facts
/// for Settings (`trackerList`).
extension AppModel {
    /// Time between scheduled tracker list checks.
    static let trackerListInterval: Duration = .seconds(24 * 60 * 60)

    /// Check the tracker list now, if automatic updates are on, log a new
    /// list or a failure in the Activity log, and read the list's facts again
    /// (Settings shows when it was updated and whether the check failed).
    ///
    /// - Returns: The core's outcome, or `nil` when updates are off.
    @discardableResult
    func refreshTrackerList() async -> TrackerListRefresh? {
        guard environment.startsServices, privacy.updatesTrackerListAutomatically else {
            return nil
        }
        let service: MailService = self.service
        let clock: ContinuousClock = ContinuousClock()
        let started: ContinuousClock.Instant = clock.now
        guard let outcome = try? await Background.run({ service.refreshTrackerList() }) else {
            return nil
        }
        if let entry = ActivityEvents.trackerList(outcome: outcome, duration: clock.now - started, now: Date()) {
            activity.record(entry)
        }
        await loadTrackerListInfo()
        return outcome
    }

    /// Read the tracker list's facts from the core (when it was updated,
    /// whether the last check failed, whether it can be updated) for Settings › Remote content. A
    /// failed read keeps what was known.
    func loadTrackerListInfo() async {
        let service: MailService = self.service
        if let info = try? await Background.run({ try service.trackerListInfo() }) {
            trackerList = info
        }
    }

    /// Check the tracker list now and then every `interval`, replacing an
    /// earlier schedule. Each round re-reads the setting, so turning updates
    /// off stops the checks and turning them on resumes them.
    ///
    /// - Parameter interval: Time between checks.
    func startTrackerListSchedule(every interval: Duration = AppModel.trackerListInterval) {
        trackerListTask?.cancel()
        trackerListTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.refreshTrackerList()
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
            }
        }
    }
}
