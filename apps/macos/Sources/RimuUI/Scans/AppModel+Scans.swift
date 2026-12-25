import Foundation
import RimuCore
import os

/// How one round of reading scans ended.
enum ScanRound: Equatable, Sendable {
    /// It looked at attachments, and more may wait.
    case worked
    /// Nothing can be done now.
    case idle
    /// The Mac should save power, or a scan was left for later.
    case held
    /// The step failed.
    case failed
}

/// How long the reader of scans rests after each kind of round.
struct ScanPauses: Equatable, Sendable {
    /// After a round that looked at attachments.
    let worked: Duration
    /// When nothing waits (new mail is looked for again after this).
    let idle: Duration
    /// While on battery, in Low Power Mode or hot.
    let held: Duration
    /// After a failure.
    let failed: Duration

    /// The app's pauses: a breath between files, a minute when idle, half a
    /// minute while held, ten minutes after a failure.
    static let standard: ScanPauses = ScanPauses(
        worked: .milliseconds(100), idle: .seconds(60), held: .seconds(30), failed: .seconds(600))

    /// The pause after a round.
    ///
    /// - Parameter round: How the round ended.
    /// - Returns: How long to rest before the next one.
    func after(_ round: ScanRound) -> Duration {
        switch round {
        case .worked:
            return worked
        case .idle:
            return idle
        case .held:
            return held
        case .failed:
            return failed
        }
    }
}

/// Making the text in pictures and scanned PDFs searchable, in the
/// background: the core chooses the files, newest mail first, and stores
/// what `SystemTextRecognizer` reads; the app only paces it. One file at a
/// time on a low-priority thread, and none while the Mac is on battery, in
/// Low Power Mode or hot. Every file is settled before the next, so the work
/// survives quitting.
extension AppModel {
    /// Where failures are written.
    private static let scanLog: Logger = Logger(subsystem: "app.rimu.mail", category: "scans")
    /// The longest a quit waits for the page under way to be broken off.
    static let scanStopTimeout: Duration = .seconds(2)

    /// Look at the next attachment that may be a scan, off the main thread.
    ///
    /// - Returns: How the round ended, which decides the pause before the next.
    @discardableResult
    func scanRound() async -> ScanRound {
        guard environment.power.hold() == nil else {
            return .held
        }
        let service: MailService = self.service
        let recognizer: SystemTextRecognizer = scanRecognizer
        do {
            let progress: ScanProgress = try await Background.run(qos: .utility) {
                // Counting is cheap; the recognition is loaded only for work.
                let waiting: ScanProgress = try service.recognizeScansStep(recognizer: recognizer, maxFiles: 0)
                guard waiting.remaining > 0 else {
                    return waiting
                }
                recognizer.prepare()
                return try service.recognizeScansStep(recognizer: recognizer, maxFiles: 1)
            }
            if progress.interrupted {
                return .held
            }
            return progress.lookedAt > 0 ? .worked : .idle
        } catch {
            Self.scanLog.error("Could not read scans: \(ErrorText.describe(error), privacy: .private)")
            return .failed
        }
    }

    /// Read scans in the background from now on, replacing an earlier loop.
    /// Runs until cancelled.
    ///
    /// - Parameter pauses: The rest after each kind of round.
    func startReadingScans(pauses: ScanPauses = .standard) {
        scanTask?.cancel()
        guard environment.startsServices else {
            return
        }
        scanTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let round = await self?.scanRound() else {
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

    /// Stop reading scans before quitting, and wait shortly for the file
    /// under way to be put back: one that is cut off by the end of the app
    /// would count as a file that ends the app.
    func stopReadingScans() async {
        guard let scanTask else {
            return
        }
        scanTask.cancel()
        scanRecognizer.stop()
        _ = await Deadline.wait(for: scanTask, timeout: Self.scanStopTimeout)
    }
}
