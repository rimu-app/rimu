import Foundation
import RimuCore

/// What Rimu finishes before it quits.
extension AppModel {
    /// The longest a quit waits to reach the servers with waiting mail. A
    /// message already being handed over is waited for beyond it.
    public static let quitSendTimeout: Duration = .seconds(10)

    /// Before quitting: save every open draft worth keeping, in a compose
    /// window or a quick reply's box, wait for boxes just left, let an account removal under way finish, waiting at most `timeout`; send the
    /// mail waiting in the Outbox (`sendWaitingMail`); then stop live
    /// updates and the reading of scans, and detach the observer.
    ///
    /// - Parameters:
    ///   - timeout: The longest the quit may wait for saves.
    ///   - sendTimeout: The longest it waits to reach the servers with waiting mail.
    /// - Returns: `true` when every save finished in time.
    public func prepareForQuit(timeout: Duration, sendTimeout: Duration = AppModel.quitSendTimeout) async -> Bool {
        let drafts: [ComposeModel] = openDrafts.filter(\.shouldSave)
        let removals: [Task<Void, Error>] = Array(accountRemovals.values)
        let saving: Task<Void, Never> = Task { @MainActor in
            for draft in drafts {
                await draft.writeOrDrop()
            }
            await compose.closingFinished()
            for removal in removals {
                _ = try? await removal.value
            }
        }
        let finished: Bool = await Deadline.wait(for: saving, timeout: timeout)
        await sendWaitingMail(timeout: sendTimeout)
        await push.stopAll()
        await stopReadingScans()
        let service: MailService = self.service
        _ = try? await Background.run { service.setObserver(observer: nil) }
        eventRelay = nil
        return finished
    }

    /// Send what waits in the Outbox now: a message still in its undo-send
    /// delay goes at once, since nothing would send it until the next
    /// launch. Mail scheduled with Send Later keeps its time, and failed
    /// mail waits for Retry.
    ///
    /// Returns when the passes are over, or after `timeout` when no message
    /// is being handed over: breaking a transfer off would leave it unknown
    /// whether the message arrived. What was not sent stays in the Outbox
    /// for the next launch.
    ///
    /// - Parameter timeout: The longest wait to reach the servers.
    private func sendWaitingMail(timeout: Duration) async {
        let waiting: [OutboxEntry] = await waitingMailToSend()
        guard !waiting.isEmpty else {
            return
        }
        let service: MailService = self.service
        for entry in waiting where entry.status == .queued {
            _ = try? await Background.run { try service.sendNow(outboxId: entry.id) }
            delivery.cancelSend(outboxID: entry.id)
        }
        let delivery: DeliveryCoordinator = self.delivery
        let accounts: Set<Int64> = Set(waiting.map(\.accountId))
        let sending: Task<Void, Never> = Task { @MainActor in
            await delivery.deliverAndWait(accounts)
        }
        var finished: Bool = await Deadline.wait(for: sending, timeout: timeout)
        while !finished, await waitingMailToSend().contains(where: { $0.status == .sending }) {
            finished = await Deadline.wait(for: sending, timeout: .milliseconds(500))
        }
    }

    /// The Outbox messages a quit sends or waits for.
    ///
    /// - Returns: Messages being sent and queued ones that are not
    ///   scheduled; none when the Outbox cannot be read.
    private func waitingMailToSend() async -> [OutboxEntry] {
        let service: MailService = self.service
        let entries: [OutboxEntry] = (try? await Background.run { try service.waitingOutbox() }) ?? []
        return entries.filter { entry in
            switch entry.status {
            case .queued:
                return !entry.scheduled
            case .sending:
                return true
            case .sent, .failed:
                return false
            }
        }
    }
}
