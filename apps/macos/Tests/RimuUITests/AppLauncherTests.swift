import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// What the launcher shows for each way opening the core fails, and what the
/// recovery window's buttons do, over a fake core.
@MainActor
final class AppLauncherTests: XCTestCase {
    /// The answers the fake steps give, in order.
    private final class Script: @unchecked Sendable {
        /// Guards the state.
        private let lock: NSLock = NSLock()
        /// What each opening throws; `nil` opens.
        private var openings: [Error?]
        /// What each recovery throws; `nil` succeeds.
        private var recoveries: [Error?]
        /// Whether a step ran on the main thread.
        private(set) var usedMainThread: Bool = false
        /// What a recovery could not put back.
        let lost: BackupLosses
        /// The accounts a recovery could not name.
        let withoutAccount: UnknownAccounts

        /// Create a script.
        ///
        /// - Parameters:
        ///   - openings: What each opening throws; `nil` opens.
        ///   - recoveries: What each recovery throws; `nil` succeeds.
        ///   - lost: What a recovery could not put back.
        ///   - withoutAccount: The accounts it could not name.
        init(openings: [Error?], recoveries: [Error?], lost: BackupLosses, withoutAccount: UnknownAccounts) {
            self.openings = openings
            self.recoveries = recoveries
            self.lost = lost
            self.withoutAccount = withoutAccount
        }

        /// The next opening.
        func open() throws {
            try next(\.openings)
        }

        /// The next recovery.
        func recover() throws {
            try next(\.recoveries)
        }

        /// How many openings and recoveries are left.
        var left: Int {
            lock.withLock { openings.count + recoveries.count }
        }

        /// Take the next answer of a list; throws it if it is an error.
        ///
        /// - Parameter list: The list.
        private func next(_ list: ReferenceWritableKeyPath<Script, [Error?]>) throws {
            let error: Error? = lock.withLock {
                usedMainThread = usedMainThread || Thread.isMainThread
                return self[keyPath: list].removeFirst()
            }
            if let error {
                throw error
            }
        }
    }

    /// When the newest backup was made.
    private let backedUp: Date = Date(timeIntervalSince1970: 1_798_156_800)

    /// A launcher over a script, with a fake core that has three held messages.
    ///
    /// - Parameters:
    ///   - openings: What each opening throws; `nil` opens.
    ///   - recoveries: What each recovery throws; `nil` succeeds.
    ///   - lost: What a recovery could not put back.
    ///   - withoutAccount: The accounts it could not name.
    /// - Returns: The launcher and the script.
    private func makeLauncher(
        _ openings: [Error?], recoveries: [Error?] = [], lost: BackupLosses = BackupLosses(outgoingMessages: 1),
        withoutAccount: UnknownAccounts = UnknownAccounts()
    ) -> (AppLauncher, Script) {
        let script: Script = Script(openings: openings, recoveries: recoveries, lost: lost, withoutAccount: withoutAccount)
        let backedUp: Date = self.backedUp
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        for id: Int64 in 30...32 {
            service.addOutboxEntry(id: id, accountID: 1, subject: "Plan", to: [], status: .failed)
        }
        let steps: LaunchSteps = LaunchSteps(
            prepare: { .directory(DataDirectory(url: URL(fileURLWithPath: "/none"))) },
            open: { _ in
                try script.open()
                return service
            },
            recover: { _ in
                try script.recover()
                return RecoveryResult(
                    salvaged: FakeBackupStore.counts(outbox: 2), salvagedAll: false,
                    fromBackup: FakeBackupStore.counts(outbox: 1), backupCreatedAt: nil, damagedFiles: "", keptMessages: 0,
                    lost: script.lost, withoutAccount: script.withoutAccount)
            },
            newestBackup: { _ in backedUp },
            makeModel: { service, _ in
                AppModel(
                    service: service,
                    secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }))
            })
        return (AppLauncher(steps: steps), script)
    }

    /// The text a failed start shows.
    ///
    /// - Parameter launcher: The launcher.
    /// - Returns: The text; `nil` in any other state.
    private func failure(_ launcher: AppLauncher) -> String? {
        guard case .failed(let text) = launcher.state else {
            return nil
        }
        return text
    }

    /// A core that opens starts the app, off the main thread.
    func testOpens() async {
        let (launcher, script) = makeLauncher([nil])
        await launcher.launch()
        XCTAssertNotNil(launcher.model)
        XCTAssertNil(launcher.problem)
        XCTAssertNil(launcher.model?.heldMessagesBanner, "failed mail alone is not mail that came back")
        XCTAssertFalse(script.usedMainThread)
        await launcher.launch()
        XCTAssertEqual(script.left, 0, "launches once")
    }

    /// Damage, a newer database and a full disk have windows of their own.
    func testProblemsWithAWindow() async {
        let expected: [(OpenError, StartProblem)] = [
            (.Damaged(message: "x"), .damaged(backup: backedUp)), (.NewerVersion(message: "x"), .newerVersion),
            (.DiskFull(message: "x"), .diskFull),
        ]
        for (error, problem) in expected {
            let (launcher, _) = makeLauncher([error])
            await launcher.launch()
            XCTAssertEqual(launcher.problem, problem)
            XCTAssertNil(launcher.model)
        }
    }

    /// The other errors keep the text in the main window.
    func testOtherErrors() async {
        for error: OpenError in [.NoPermission(message: "why"), .InUse(message: "why"), .Other(message: "why")] {
            let (launcher, _) = makeLauncher([error])
            await launcher.launch()
            XCTAssertNil(launcher.problem)
            XCTAssertEqual(failure(launcher), "Could not open /none: why")
        }
    }

    /// A restore that lost no file but an account says so.
    func testRestoreWithoutAnAccount() async {
        let (launcher, _) = makeLauncher(
            [OpenError.Damaged(message: "x"), nil], recoveries: [nil], lost: BackupLosses(),
            withoutAccount: UnknownAccounts(accounts: 1, rules: 1))
        await launcher.launch()
        await launcher.restore()
        XCTAssertEqual(launcher.model?.backup.recoveryLoss?.title, "1 account could not be restored")
        XCTAssertEqual(launcher.model?.backup.recoveryLoss?.detail, "Add it again. 1 rule is lost.")
    }

    /// Restore replaces the database, opens it and announces what came back.
    func testRestore() async {
        let (launcher, script) = makeLauncher([OpenError.Damaged(message: "x"), nil], recoveries: [nil])
        await launcher.launch()
        await launcher.restore()
        XCTAssertEqual(launcher.model?.heldMessagesBanner?.title, "3 unsent messages are in the Outbox")
        XCTAssertEqual(launcher.model?.backup.recoveryLoss?.title, "1 unsent message could not be restored")
        XCTAssertEqual(launcher.model?.backup.recoveryLoss?.detail, "Its file is missing from the backup.")
        await launcher.model?.selectMailbox(10)
        XCTAssertNil(launcher.model?.backup.recoveryLoss, "it goes when the user moves on")
        XCTAssertFalse(launcher.isWorking)
        XCTAssertFalse(script.usedMainThread)
        XCTAssertEqual(script.left, 0)
    }

    /// A restore that fails says why and can be tried again.
    func testRestoreFails() async {
        let (launcher, _) = makeLauncher(
            [OpenError.Damaged(message: "x"), nil], recoveries: [BackupFailure.NoPermission(message: "x"), nil])
        await launcher.launch()
        await launcher.restore()
        XCTAssertEqual(launcher.problem, .damaged(backup: backedUp))
        XCTAssertEqual(launcher.restoreFailure, "Rimu has no permission.")
        XCTAssertFalse(launcher.isWorking)
        await launcher.restore()
        XCTAssertNotNil(launcher.model)
        XCTAssertNil(launcher.restoreFailure)
    }

    /// A database that is in order after all opens; a full disk and a newer
    /// database change the window.
    func testRestoreTurnsOutOtherwise() async {
        let (fine, _) = makeLauncher(
            [OpenError.Damaged(message: "x"), nil], recoveries: [BackupFailure.NotDamaged(message: "x")])
        await fine.launch()
        await fine.restore()
        XCTAssertNotNil(fine.model)
        let (full, _) = makeLauncher([OpenError.Damaged(message: "x")], recoveries: [BackupFailure.DiskFull(message: "x")])
        await full.launch()
        await full.restore()
        XCTAssertEqual(full.problem, .diskFull)
        let (newer, _) = makeLauncher(
            [OpenError.Damaged(message: "x")], recoveries: [BackupFailure.NewerVersion(message: "x")])
        await newer.launch()
        await newer.restore()
        XCTAssertEqual(newer.problem, .newerVersion)
    }

    /// "Try Again" opens once more; restoring is only for damage.
    func testTryAgain() async {
        let (launcher, script) = makeLauncher([OpenError.DiskFull(message: "x"), OpenError.DiskFull(message: "x"), nil])
        await launcher.launch()
        await launcher.restore()
        XCTAssertEqual(script.left, 2)
        await launcher.retry()
        XCTAssertEqual(launcher.problem, .diskFull)
        XCTAssertFalse(launcher.isWorking)
        await launcher.retry()
        XCTAssertNotNil(launcher.model)
    }
}
