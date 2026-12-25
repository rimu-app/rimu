import Foundation
import RimuCore

/// Search by meaning as the user's choice: the answer on the onboarding
/// step, the switch in Settings › General, and the download of the model it
/// needs. The model is fetched only after the user agreed, in the
/// background loop that also indexes mail for meaning
/// (`startMeaningIndexing`), so quitting loses nothing: the next launch
/// continues the download where it stopped.
extension AppModel {
    /// Progress is shown after at least this many new bytes (the core
    /// reports about every 256 KB).
    static let searchModelProgressStep: UInt64 = 1_000_000

    /// The model's size in bytes, for the onboarding step's note.
    public var searchModelSize: UInt64 {
        service.searchModelSize()
    }

    /// Whether the switch in Settings shows on.
    public var searchByMeaningIsOn: Bool {
        general.searchByMeaning ?? false
    }

    /// What the row in Settings › General shows: the switch, and under its
    /// label the download's state while the switch is on.
    public var searchByMeaningRow: SearchByMeaningRowState {
        if let pinned = activity.snapshotSearchByMeaning {
            return pinned
        }
        return SearchByMeaningRowState(
            isOn: searchByMeaningIsOn, state: searchByMeaningIsOn ? activity.searchModel : nil)
    }

    /// Whether to show the "Search by meaning" step after an account was
    /// added: only while the user has not chosen and the model is not on
    /// disk already (an install that has it is taken as "on").
    ///
    /// - Returns: `true` when the step should show.
    func shouldOfferSearchByMeaning() async -> Bool {
        guard general.searchByMeaning == nil else {
            return false
        }
        let service: MailService = self.service
        let ready: Bool = (try? await Background.run { service.searchModelReady() }) ?? true
        return !ready
    }

    /// The user's choice, from the onboarding step or the switch. On: the
    /// model downloads in the background if it is not on disk, then mail is
    /// indexed for meaning. Off: a running download stops (what it fetched
    /// is kept), nothing more is indexed and searches match by words only.
    ///
    /// - Parameter enabled: Whether the user wants search by meaning.
    public func setSearchByMeaning(_ enabled: Bool) {
        general.searchByMeaning = enabled
        if !enabled {
            activity.searchModel = nil
            activity.meaning = nil
            let service: MailService = self.service
            Task {
                _ = try? await Background.run {
                    service.stopSearchModelDownload()
                    _ = service.setSearchByMeaning(enabled: false)
                }
            }
        } else if case .downloading = activity.searchModel {
            // Already on its way.
            return
        } else {
            activity.searchModel = nil
        }
        startMeaningIndexing()
    }

    /// "Retry" after a failed download: try again now instead of waiting.
    public func retrySearchModelDownload() {
        guard searchByMeaningIsOn else {
            return
        }
        activity.searchModel = nil
        startMeaningIndexing()
    }

    /// The first part of every background round: bring the core in line
    /// with the user's choice, downloading the model when it is wanted and
    /// not on disk. Shows the download in Activity and under the switch,
    /// and logs when it is done or failed.
    ///
    /// - Returns: `.ready` when mail can be indexed for meaning now.
    func searchModelRound() async -> SearchModelRound {
        let service: MailService = self.service
        guard let (ready, isOn) = try? await Background.run({ (service.searchModelReady(), service.searchByMeaning()) })
        else {
            return .off
        }
        if general.searchByMeaning == nil, ready {
            // The model was there before the choice existed: that install had search by meaning.
            general.searchByMeaning = true
        }
        guard searchByMeaningIsOn else {
            if isOn {
                _ = try? await Background.run { service.setSearchByMeaning(enabled: false) }
            }
            return .off
        }
        if !ready {
            switch await downloadSearchModel() {
            case .ready:
                break
            case .off:
                return .off
            case .busy:
                return .busy
            case .failed:
                return .failed
            }
        } else if activity.searchModel != nil {
            activity.searchModel = nil
        }
        guard searchByMeaningIsOn else {
            return .off
        }
        if !isOn || !ready {
            let on: Bool = (try? await Background.run { service.setSearchByMeaning(enabled: true) }) ?? false
            return on ? .ready : .off
        }
        return .ready
    }

    /// Download the model off the main thread, showing its progress.
    ///
    /// - Returns: `.ready` when the model is complete, `.off` when the
    ///   download was stopped, `.busy` when another one is still winding
    ///   down, `.failed` after an error (shown and logged).
    private func downloadSearchModel() async -> SearchModelRound {
        let service: MailService = self.service
        let total: UInt64 = service.searchModelSize()
        if activity.searchModel == nil || activity.searchModel == .failed {
            activity.searchModel = .downloading(done: 0, total: total)
        }
        let throttle: SearchModelProgressThrottle = SearchModelProgressThrottle(step: Self.searchModelProgressStep)
        let outcome: SearchModelDownload
        do {
            outcome = try await Background.run(qos: .utility) { [weak self] in
                try service.downloadSearchModel { [weak self] done, total in
                    guard throttle.shouldReport(done: done, total: total) else {
                        return
                    }
                    Task { @MainActor [weak self] in
                        self?.showSearchModelProgress(done: done, total: total)
                    }
                }
            }
        } catch let error as RimuError {
            if case .Invalid = error {
                // A download that was just stopped has not returned yet.
                return .busy
            }
            return searchModelFailed(error)
        } catch {
            return searchModelFailed(error)
        }
        switch outcome {
        case .ready:
            activity.searchModel = nil
            activity.record(ActivityEvents.searchModelDownloaded(bytes: total, now: Date()))
            return .ready
        case .stopped:
            // Switched back on meanwhile: the next download owns the card.
            if !searchByMeaningIsOn {
                activity.searchModel = nil
            }
            return .off
        }
    }

    /// Show a download's progress, unless the download is over (progress
    /// that arrives late must not bring the card back).
    ///
    /// - Parameters:
    ///   - done: Bytes on disk.
    ///   - total: The model's size.
    func showSearchModelProgress(done: UInt64, total: UInt64) {
        guard case .downloading(let shown, _) = activity.searchModel, done >= shown else {
            return
        }
        activity.searchModel = .downloading(done: done, total: total)
    }

    /// Show and log a failed download.
    ///
    /// - Parameter error: What failed.
    /// - Returns: `.failed`.
    private func searchModelFailed(_ error: Error) -> SearchModelRound {
        activity.searchModel = .failed
        // The log keeps a repeating error to one row.
        activity.record(ActivityEvents.searchModelFailed(reason: ErrorText.describe(error), now: Date()))
        return .failed
    }
}

/// Lets through one progress report per megabyte, and always the last one.
/// Called from the downloading thread only.
final class SearchModelProgressThrottle: @unchecked Sendable {
    /// Guards `reported`.
    private let lock: NSLock = NSLock()
    /// New bytes needed before the next report.
    private let step: UInt64
    /// Bytes at the last report let through.
    private var reported: UInt64?

    /// Create a throttle.
    ///
    /// - Parameter step: New bytes needed before the next report.
    init(step: UInt64) {
        self.step = step
    }

    /// Whether to pass a report on.
    ///
    /// - Parameters:
    ///   - done: Bytes on disk.
    ///   - total: The model's size.
    /// - Returns: `true` for the first report, the last, and each one at
    ///   least a step after the previous one let through.
    func shouldReport(done: UInt64, total: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let reported, done < total, done < reported + step {
            return false
        }
        reported = done
        return true
    }
}
