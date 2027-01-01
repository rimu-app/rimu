import Foundation
import RimuCore

/// What Rimu finishes before it quits.
extension AppModel {
    /// The longest a quit waits to reach the servers with waiting mail. A
    /// message already being handed over is waited for beyond it.
    public static let quitSendTimeout: Duration = .seconds(10)

    /// The steps of a quit.
    ///
    /// - Parameter timeout: The longest it may wait for saves.
    /// - Returns: The steps, for `QuitCoordinator`; they hold the model weakly.
    func quitWork(timeout: Duration) -> QuitWork {
        QuitWork(
            begin: { [weak self] in self?.noteQuitRequest() },
            save: { [weak self] in await self?.prepareForQuit(timeout: timeout, without: $0) ?? .saved },
            version: { [weak self] in self?.quitEditor($0)?.quitVersion },
            ask: { [weak self] in await self?.askAboutUnsaved($0) ?? .quitAnyway },
            showQuestion: { [weak self] in self?.showQuitQuestion() },
            dropQuestion: { [weak self] in self?.quitQuestion.answer(.quitAnyway) },
            send: { [weak self] in await self?.sendWaitingMail() },
            stop: { [weak self] in await self?.stopForQuit() },
            hasUnsaved: { [weak self] in self?.hasUnsavedAtQuit(without: $0) ?? false },
            resume: { [weak self] in self?.resumeAfterQuit() },
            stay: { [weak self] in self?.showUnsaved($0) })
    }

    /// The app was asked to quit: a file that could not be added to a draft
    /// counts from now on, or from when its editor left the screen. The
    /// first save begins later, and one can fail in between.
    func noteQuitRequest() {
        failuresBeforeQuit = Dictionary(
            uniqueKeysWithValues: quitEditors(with: compose.leftEditors).map { ($0.id, $0.failuresSeen) })
    }

    /// Before quitting: save every open draft worth keeping, in a compose
    /// window or a quick reply's box, and those of boxes just left, and let
    /// an account removal under way finish, waiting at most `timeout`.
    /// Nothing else changes, so the app can stay open when a draft is not saved.
    /// A file that could not be added counts from the request on
    /// (`noteQuitRequest`), also when that was between two saves: the user has not decided about it.
    /// Trying again
    /// does not read the file again, so it counts until the app stays
    /// (`showUnsaved`) or the user quits without that draft.
    ///
    /// - Parameters:
    ///   - timeout: The longest the quit may wait for saves.
    ///   - givenUp: What the user quits without. An editor that still holds
    ///     just that is not waited for; one that holds something else by now is
    ///     saved, and what could not be added to it before is settled.
    /// - Returns: Whether everything is saved now; if not, which editors
    ///   hold something unsaved. An account removal that is not over does not count.
    func prepareForQuit(timeout: Duration, without givenUp: [UUID: QuitVersion] = [:]) async -> QuitPreparation {
        let end: ContinuousClock.Instant = .now + timeout
        let removals: [Task<Void, Error>] = Array(accountRemovals.values)
        // Turning the search off is done at the next launch if it is not over in time.
        let searchChoice: Task<Void, Never>? = encryption.searchesEncryptedMail ? nil : encryption.searchChoiceWriter
        let removing: Task<Void, Never> = Task { @MainActor in
            for removal in removals {
                _ = try? await removal.value
            }
            await searchChoice?.value
            await self.searchChoiceStored()
        }
        // Held here: nothing else may hold an editor whose box was left.
        let left: [ComposeModel] = compose.leftEditors
        if failuresBeforeQuit == nil {
            noteQuitRequest()
        }
        var failures: [UUID: Int] = failuresBeforeQuit ?? [:]
        // The user decided about those: only later ones are asked about.
        failures.merge(givenUp.mapValues(\.failedAdditions)) { max($0, $1) }
        failuresBeforeQuit = failures
        var editors: [ComposeModel] = quitEditors(with: left, without: givenUp).filter {
            $0.shouldSave || isUnfinished($0, failures: failures)
        }
        var outcome: QuitPreparation
        repeat {
            outcome = await save(editors, until: end, failures: failures)
            _ = await Deadline.wait(for: removing, timeout: end - .now)
            // An edit made meanwhile, or a draft moved off a removed account.
            editors = quitEditors(with: left, without: givenUp).filter { isUnfinished($0, failures: failures) }
        } while outcome == .saved && !editors.isEmpty
        for editor in left
        where (editor.holdsUnsaved || editor.owesDeletion) && quickReply(composeID: editor.id) == nil
            && compose.model(for: editor.id) == nil
        {
            compose.keepUnsaved(editor)
        }
        return outcome
    }

    /// Whether an editor holds something the quit's saves did not write,
    /// because it came after them.
    ///
    /// - Parameter givenUp: What the user quits without; an editor that still holds just that does not count.
    /// - Returns: `true` when there is such an editor.
    func hasUnsavedAtQuit(without givenUp: [UUID: QuitVersion]) -> Bool {
        quitEditors(with: compose.leftEditors, without: givenUp).contains {
            isUnfinished($0, failures: failuresBeforeQuit ?? [$0.id: $0.failuresSeen])
        }
    }

    /// Whether an editor keeps the app from quitting.
    ///
    /// - Parameters:
    ///   - editor: The editor.
    ///   - failures: What `failuresBeforeQuit` holds; an editor not in it was opened later.
    /// - Returns: `true` when it holds something unsaved, the user emptied
    ///   its draft and that is still stored, or something could
    ///   not be added to it since the app was asked to quit. A draft without
    ///   an account that the core keeps is not lost by quitting: the next
    ///   start opens it again.
    private func isUnfinished(_ editor: ComposeModel, failures: [UUID: Int]) -> Bool {
        editor.isUnsettled || editor.hasFailedAddition(since: failures[editor.id] ?? 0)
    }

    /// The editors a quit looks at.
    ///
    /// - Parameters:
    ///   - left: Editors whose box was left.
    ///   - givenUp: What the user quits without.
    /// - Returns: Those left and every open one, each once, but for those that still hold just what was given up.
    private func quitEditors(with left: [ComposeModel], without givenUp: [UUID: QuitVersion] = [:]) -> [ComposeModel] {
        var seen: Set<UUID> = []
        return (openDrafts + left).filter { seen.insert($0.id).inserted && givenUp[$0.id] != $0.quitVersion }
    }

    /// One of the editors a quit looks at.
    ///
    /// - Parameter id: The editor's id.
    /// - Returns: The editor, or `nil` when it is gone.
    private func quitEditor(_ id: UUID) -> ComposeModel? {
        quitEditors(with: compose.leftEditors).first { $0.id == id }
    }

    /// Save some editors side by side, so that one that hangs keeps no other from it.
    ///
    /// - Parameters:
    ///   - editors: The editors.
    ///   - end: When to give up.
    ///   - failures: What `failuresBeforeQuit` holds.
    /// - Returns: How it ended.
    private func save(
        _ editors: [ComposeModel], until end: ContinuousClock.Instant, failures: [UUID: Int]
    ) async -> QuitPreparation {
        var outcomes: [UUID: QuitPreparation.DraftOutcome] = [:]
        let saving: [Task<Void, Never>] = editors.map { editor in
            Task { @MainActor in outcomes[editor.id] = await editor.saveForQuit(until: end, failures: failures[editor.id] ?? 0) }
        }
        let all: Task<Void, Never> = Task {
            for save in saving {
                await save.value
            }
        }
        _ = await Deadline.wait(for: all, timeout: end - .now)
        return QuitPreparation.of(editors.map { ($0.id, outcomes[$0.id] ?? .timedOut) })
    }

    /// The last step before quitting: stop live updates and the reading of
    /// scans, and detach the observer.
    func stopForQuit() async {
        // A quit that was given up may still be starting them again.
        await resuming?.value
        await push.stopAll()
        await stopReadingScans()
        let service: MailService = self.service
        _ = try? await Background.run { service.setObserver(observer: nil) }
        eventRelay = nil
    }

    /// The quit was given up after `stopForQuit`: attach the observer and
    /// start live updates and the reading of scans again.
    func resumeAfterQuit() {
        // The stopped recognizer reads nothing any more.
        scanRecognizer = SystemTextRecognizer(power: environment.power)
        startReadingScans()
        resuming = Task { @MainActor [weak self] in
            await self?.installObserver()
            for account in self?.sidebar.accounts ?? [] {
                await self?.push.startIfNeeded(account)
            }
        }
    }

    /// Ask about a draft that is not saved, over the main window.
    ///
    /// - Parameter id: Its editor.
    /// - Returns: The answer; to try again for an editor that is gone, which has nothing to save any more.
    private func askAboutUnsaved(_ id: UUID) async -> QuitAnswer {
        guard let editor = quitEditor(id) else {
            return .tryAgain
        }
        // Another question stays for later, behind this one.
        for overlay in WindowOverlay.allCases where !overlay.isQuestion {
            overlay.close(in: self)
        }
        environment.activateApp()
        environment.showMainWindow()
        let failures: Int = failuresBeforeQuit.map { $0[id] ?? 0 } ?? editor.failuresSeen
        return await quitQuestion.ask(
            QuitQuestion(subject: editor.draft.subject, reason: editor.unsavedReason(since: failures)))
    }

    /// Bring the main window to the front while it shows a question.
    private func showQuitQuestion() {
        guard quitQuestion.question != nil else {
            return
        }
        environment.activateApp()
        environment.showMainWindow()
    }

    /// The app stays open because drafts are not saved: bring them to the
    /// front, the first on top, each where it is written and with the error
    /// it shows there. The user sees what could not be added to them, so the
    /// next quit does not ask about that.
    ///
    /// - Parameter ids: The editors.
    func showUnsaved(_ ids: [UUID]) {
        failuresBeforeQuit = nil
        environment.activateApp()
        // Every other window is opened from the main one, which may be the one just closed.
        environment.showMainWindow()
        for id in ids.reversed() {
            compose.model(for: id)?.failuresWhenLeft = nil
            guard let quick = quickReply(composeID: id) else {
                compose.requestWindow(id)
                continue
            }
            if !quick.isOpen {
                quick.open()
            }
            if let window = messageWindows.windows.first(where: { $0.reader.quickReply === quick }) {
                messageWindows.requestWindow(window.id)
            } else if let tab = tabs.tabs.first(where: { $0.reader.quickReply === quick }) {
                tabs.activate(tab)
            } else {
                tabs.selectMailbox()
            }
        }
    }

    /// Send what waits in the Outbox now: a message still in its undo-send
    /// delay goes at once, since nothing would send it until the next
    /// launch. Mail scheduled with Send Later keeps its time, and failed
    /// mail waits for Retry.
    ///
    /// A snapshot run sends nothing and leaves the queue as it is.
    ///
    /// Returns when the passes are over, or after `timeout` when no message
    /// is being handed over: breaking a transfer off would leave it unknown
    /// whether the message arrived. What was not sent stays in the Outbox
    /// for the next launch.
    ///
    /// - Parameter timeout: The longest wait to reach the servers.
    func sendWaitingMail(timeout: Duration = AppModel.quitSendTimeout) async {
        guard environment.startsServices else {
            return
        }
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
