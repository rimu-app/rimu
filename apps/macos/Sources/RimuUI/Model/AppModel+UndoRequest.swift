import Foundation
import RimuCore

/// What the core said about something that can be taken back for a limited time only.
enum TimedUndoAnswer: Sendable {
    /// It was not asked: what is taken back has no time limit.
    case notAsked
    /// Whether a queued message was still there to be cancelled.
    case cancelled(Bool)
    /// A send was taken back: it is a saved draft again, in the editor it was sent from.
    case reopened(ComposeModel)
    /// The saved draft a message became that has no editor; `nil` when it had left the Outbox.
    case draft(TakenBack?)
    /// What came back of a deletion.
    case batch(BatchUndoResult)
    /// It could not be asked, and why.
    case failed(String)
}

/// What became of an Undo.
enum UndoOutcome {
    /// It is as it was before.
    case takenBack
    /// It is not, or not all of it, and can not be tried again; something on screen says why.
    case refused
    /// An error kept it from being undone, with nothing changed: it can be tried again.
    case failed

    /// The outcome of an Undo that is not tried again.
    ///
    /// - Parameter isTakenBack: Whether it was taken back.
    /// - Returns: `.takenBack` or `.refused`.
    static func of(_ isTakenBack: Bool) -> UndoOutcome {
        isTakenBack ? .takenBack : .refused
    }
}

/// An Undo somebody asked for.
struct UndoRequest {
    /// What to take back.
    let offer: UndoOffer
    /// What the core says to it, asked with the click or key itself when
    /// that can come too late (`UndoOffer.hasTimeLimit`); `nil` for anything else.
    let answer: Task<TimedUndoAnswer, Never>?
    /// `UserChoices.inList` when it was asked for, or when it began, for one
    /// that waited: the cursor goes back only while nothing was chosen in
    /// the list since.
    var choice: Int
    /// Notes that a queued message is being taken back, which the removal of
    /// its account waits for (`workUnderWay`); `nil` for anything else.
    let work: UUID?
    /// Whether it was given in the Settings window, on its bar or with
    /// `⌘Z`: a failure of what Settings can retry shows there.
    let isFromSettings: Bool
}

/// Undo: what it is about, and when it is done. Something with a time limit
/// is taken back at the click or key, whatever else is under way; what that
/// changes on screen comes after the commands given before, as every other Undo does.
extension AppModel {
    /// The notice when a message can not be taken back any more.
    static let alreadyOnItsWay: String = "Too late to undo: the message is already on its way."

    /// Undo the newest action of the history (`z`, `⌘Z`, Edit › Undo, the
    /// palette), with no time limit; each call steps one action further back.
    /// What is still being moved or marked is over first, as that can be the newest.
    /// The window that has the keyboard now is the one it was given in, also when it waits.
    ///
    /// - Parameter given: The order of the window it is given in; `nil` for the one with the keyboard.
    /// - Returns: The task.
    @discardableResult
    func startUndo(in given: CommandOrder? = nil) -> Task<Void, Never> {
        let order: CommandOrder = given ?? messageWindows.focused?.commandOrder ?? commandOrder
        let isFromSettings: Bool = settings.isInFront
        guard mustWait(.undo, in: order) else {
            return beginUndo(undoRequest(in: order, isFromSettings: isFromSettings), in: order, isFromSettings: isFromSettings)
        }
        // What waits begins outside this task, and opens the same editor.
        let editor: UUID? = EditorsAhead.asked
        guard let offer = undoTarget(in: order), offer.hasTimeLimit else {
            let turn: CommandTurn = order.enqueue(historyEffect: .takes) { [self] turn in
                EditorsAhead.$asked.withValue(editor) {
                    beginUndo(
                        undoRequest(in: order, except: turn, isFromSettings: isFromSettings), in: order, as: turn,
                        isFromSettings: isFromSettings)
                }
            }
            return Task { await turn.finished() }
        }
        let request: UndoRequest = undoRequest(for: offer, isFromSettings: isFromSettings)
        let turn: CommandTurn = order.enqueue(
            historyEffect: .none,
            remainder: { [self] in
                // Taken back is taken back: the draft has to open, say.
                let running: CommandTurn? = order.running
                return EditorsAhead.$asked.withValue(editor) {
                    Task {
                        await running?.ended()
                        await takeBack(request)
                    }
                }
            },
            { [self] turn in
                EditorsAhead.$asked.withValue(editor) { beginUndo(request, in: order, as: turn) }
            })
        return Task { await turn.finished() }
    }

    /// Undo the action on the undo bar (its Undo button, or `z` in Settings
    /// while the bar shows); it leaves the history too.
    ///
    /// - Returns: The task.
    @discardableResult
    public func startUndoFromBar() -> Task<Void, Never> {
        // An offer of Settings has its bar there, where nothing is over it.
        guard let offer = undo.offer else {
            return Task {}
        }
        let isFromSettings: Bool = UndoToastStyle.showsInSettings(offer)
        guard isFromSettings || acceptsClickInFront() else {
            return Task {}
        }
        return startUndo(of: offer, isFromSettings: isFromSettings)
    }

    /// Carry out `startUndoFromBar` and wait for it.
    public func undoFromBar() async {
        await startUndoFromBar().value
    }

    /// Undo one action, chosen with the pointer.
    ///
    /// - Parameters:
    ///   - offer: The action.
    ///   - isFromSettings: Whether that was in the Settings window.
    /// - Returns: The task.
    @discardableResult
    func startUndo(of offer: UndoOffer, isFromSettings: Bool = false) -> Task<Void, Never> {
        let request: UndoRequest = undoRequest(for: offer, isFromSettings: isFromSettings)
        guard !waitsForServer(offer) else {
            return Task { await takeBack(request) }
        }
        guard offer.opensText else {
            return beginUndo(request, in: commandOrder)
        }
        return startOpeningEditor { beginUndo(request, in: commandOrder) }
    }

    /// Begin an Undo that waits in no line: later commands wait for it, and
    /// it does what shows once the commands before it are over.
    ///
    /// - Parameters:
    ///   - request: What to take back; `nil` when that is known only then.
    ///   - order: The order of the window it was given in.
    ///   - given: Its turn, when it waited.
    ///   - isFromSettings: For a `nil` request, whether it was given in the Settings window.
    /// - Returns: The task.
    private func beginUndo(
        _ request: UndoRequest?, in order: CommandOrder, as given: CommandTurn? = nil, isFromSettings: Bool = false
    ) -> Task<Void, Never> {
        let turn: CommandTurn? = takeTurn(
            .undone, in: order, as: given, messages: request.flatMap { Self.messages(changedBy: $0.offer) })
        turn?.historyEffect = request == nil ? .takes : .none
        let choice: Int = choices.inList
        return Task {
            await CommandTurn.Scope.$current.withValue(turn) {
                await turn?.afterOthers()
                var request: UndoRequest? =
                    request ?? undoRequest(in: order, except: turn, isFromSettings: isFromSettings)
                turn?.historyEffect = .none
                request?.choice = choice
                await carryOut(request)
            }
            if let turn {
                order.end(turn, arrived: false)
            }
        }
    }

    /// The messages an Undo changes, for commands given in another tab meanwhile.
    ///
    /// - Parameter offer: What it takes back.
    /// - Returns: The ids; `nil` when they are not known.
    private static func messages(changedBy offer: UndoOffer) -> Set<UInt64>? {
        switch offer.kind {
        case .move(.single, let messageID), .flag(.single, let messageID):
            return [messageID]
        case .send, .scheduledSend, .outgoingCancelled, .draftDiscarded, .themeRemoved, .ruleRemoved, .templateRemoved,
            .savedSearchRemoved, .senderAddress, .labelsSorted, .done, .savedFiles, .copied:
            // No mail that is listed.
            return []
        case .move(.group, _), .flag(.group, _), .markedAllRead, .deletedForGood, .remoteSender, .senderBlock,
            .unsubscribeEmail, .inviteAnswer, .snooze, .unsnooze, .folderCreated, .folderRenamed, .folderMoved, .folderDeleted:
            return nil
        }
    }

    /// Carry out an Undo.
    ///
    /// - Parameter request: What to take back; `nil` when there is nothing.
    func carryOut(_ request: UndoRequest?) async {
        guard let request else {
            CommandTurn.Scope.current?.arrive()
            return
        }
        await takeBack(request)
    }

    /// What Undo is about when it is given now (`z`, `⌘Z`), taken out of the history.
    ///
    /// - Parameters:
    ///   - order: The order of the window it is given in.
    ///   - turn: Its own turn, when it has one.
    ///   - isFromSettings: Whether it was given in the Settings window.
    /// - Returns: The request; `nil` when there is nothing to undo, or a
    ///   command under way decides what it is.
    func undoRequest(
        in order: CommandOrder, except turn: CommandTurn? = nil, isFromSettings: Bool = false
    ) -> UndoRequest? {
        undoTarget(in: order, except: turn).map { undoRequest(for: $0, isFromSettings: isFromSettings) }
    }

    /// The action Undo is about when it is given now: the newest of the
    /// history once the commands given before it are over, in the order in
    /// which they and the actions came.
    ///
    /// - Parameters:
    ///   - order: The order of the window it is given in.
    ///   - own: Its own turn, when it has one.
    /// - Returns: The action; `nil` when there is none, or it is one of a command that is not over.
    func undoTarget(in order: CommandOrder, except own: CommandTurn? = nil) -> UndoOffer? {
        // The main window's commands change the history too.
        let turns: [CommandTurn] = order.turns + (order === commandOrder ? [] : commandOrder.turns)
        var entries: ArraySlice<UndoHistory.Entry> = undo.usableEntries()[...]
        var actions: [UndoOffer?] = []
        for turn in turns.filter({ $0 !== own }).sorted(by: { $0.given < $1.given }) {
            while let entry = entries.first, entry.given < turn.given {
                actions.append(entry.offer)
                entries.removeFirst()
            }
            switch turn.historyEffect {
            case .none:
                break
            case .adds:
                actions.append(nil)
            case .takes:
                _ = actions.popLast()
            }
        }
        actions += entries.map(\.offer)
        return actions.last ?? nil
    }

    /// Take an action out of the history to undo it. One with a time limit
    /// is asked of the core now.
    ///
    /// - Parameters:
    ///   - offer: The action.
    ///   - isFromSettings: Whether it was given in the Settings window.
    /// - Returns: The request.
    private func undoRequest(for offer: UndoOffer, isFromSettings: Bool = false) -> UndoRequest {
        undo.take(offer)
        let work: UUID? = offer.outboxID.map { workUnderWay.begin(offer.accountID ?? accountOfOutgoing($0)) }
        return UndoRequest(
            offer: offer, answer: askToTakeBack(offer), choice: choices.inList, work: work, isFromSettings: isFromSettings)
    }

    /// Ask the core to take something back before it is too late.
    ///
    /// - Parameter offer: The action.
    /// - Returns: The answer; `nil` for an action without a time limit, which waits its turn.
    private func askToTakeBack(_ offer: UndoOffer) -> Task<TimedUndoAnswer, Never>? {
        let service: MailService = self.service
        switch offer.kind {
        case .send(let outboxID):
            return askToTakeBackSend(outboxID, of: offer.accountID)
        case .unsubscribeEmail(let outboxID, _):
            return askToCancel(outboxID, of: offer.accountID) { .cancelled(try service.cancelSend(outboxId: outboxID)) }
        case .inviteAnswer(let outboxID, let messageID, let previous):
            return askToCancel(outboxID, of: offer.accountID) {
                .cancelled(try service.undoInviteAnswer(messageID: messageID, outboxID: outboxID, previous: previous))
            }
        case .deletedForGood(let batchID, _, _):
            return Self.answer { .batch(try service.undoBatch(batchId: batchID)) }
        case .scheduledSend(let outboxID):
            return Self.answer { try Self.takeBackAsDraft(outboxID, from: service) }
        case .move, .flag, .markedAllRead, .remoteSender, .senderBlock, .senderAddress, .outgoingCancelled,
            .draftDiscarded, .themeRemoved, .ruleRemoved, .templateRemoved, .savedSearchRemoved, .snooze, .unsnooze, .done,
            .savedFiles, .copied, .folderCreated, .folderRenamed, .folderMoved, .labelsSorted, .folderDeleted:
            return nil
        }
    }

    /// Take a send back. A message belongs to its number in the Outbox, not
    /// to the editor it was sent from, which may send again: its editor is
    /// the one whose newest send it is, it stays until the answer is here
    /// (`ComposeCenter.forget(sentAs:)`), and only while it is still about
    /// this message is it written in again. The core makes the message a
    /// saved draft in the step that takes it out of the Outbox, so it is
    /// stored whatever happens next. That draft becomes the editor's, which
    /// writes its own text over it. Without an editor, or when the draft was
    /// opened from a list before the answer was here, the draft opens by itself.
    ///
    /// - Parameters:
    ///   - outboxID: The message.
    ///   - accountID: Its account.
    /// - Returns: The answer.
    private func askToTakeBackSend(_ outboxID: Int64, of accountID: Int64?) -> Task<TimedUndoAnswer, Never> {
        let service: MailService = self.service
        let taking: Task<TimedUndoAnswer, Never> = askToCancel(outboxID, of: accountID) {
            try Self.takeBackAsDraft(outboxID, from: service)
        }
        guard let editor = compose.editor(sentAs: outboxID) else {
            return taking
        }
        compose.beginTakingBack(outboxID)
        return Task {
            let answer: TimedUndoAnswer = await taking.value
            guard case .draft(let taken?) = answer, editor.phase == .sent(outboxID: outboxID),
                compose.editors(ofDraft: taken.draftId).isEmpty, !compose.isGone(taken.draftId)
            else {
                compose.endTakingBack(outboxID, isTakenBack: false)
                if case .draft(_?) = answer {
                    compose.forget(sentAs: outboxID)
                }
                return answer
            }
            compose.endTakingBack(outboxID, isTakenBack: true)
            await editor.goOn(asDraft: taken.draftId)
            return .reopened(editor)
        }
    }

    /// Make a queued message a saved draft, in one step of the core.
    ///
    /// - Parameters:
    ///   - outboxID: The message.
    ///   - service: The core.
    /// - Returns: The draft; none when the message is being sent, or was
    ///   sent or cancelled.
    /// - Throws: The core's error, when the message waits as before.
    nonisolated private static func takeBackAsDraft(_ outboxID: Int64, from service: MailService) throws -> TimedUndoAnswer {
        do {
            return .draft(try service.outgoingToDraft(outboxId: outboxID))
        } catch {
            // The core refuses one that is being sent with an error like any other.
            guard let waiting = try? service.waitingOutbox() else {
                throw error
            }
            switch waiting.first(where: { $0.id == outboxID })?.status {
            case nil, .sending, .sent:
                return .draft(nil)
            case .queued, .failed:
                throw error
            }
        }
    }

    /// Stop the timer of a queued message and ask the core to cancel it.
    /// When that fails the message is still queued, and its timer runs again.
    ///
    /// - Parameters:
    ///   - outboxID: The message.
    ///   - accountID: Its account.
    ///   - cancel: The core's call; returns its answer.
    /// - Returns: The answer.
    private func askToCancel(
        _ outboxID: Int64, of accountID: Int64?, _ cancel: @escaping @Sendable () throws -> TimedUndoAnswer
    ) -> Task<TimedUndoAnswer, Never> {
        delivery.cancelSend(outboxID: outboxID)
        let asking: Task<TimedUndoAnswer, Never> = Self.answer(cancel)
        return Task {
            let answer: TimedUndoAnswer = await asking.value
            if case .failed = answer, let accountID {
                delivery.schedule(
                    .send(outboxID: outboxID, accountID: accountID),
                    after: DeliveryCoordinator.sendDelay(undoSeconds: general.undoSendSeconds))
            }
            return answer
        }
    }

    /// Ask the core off the main thread.
    ///
    /// - Parameter call: The call.
    /// - Returns: Its answer, or why there is none.
    private static func answer(
        _ call: @escaping @Sendable () throws -> TimedUndoAnswer
    ) -> Task<TimedUndoAnswer, Never> {
        Task {
            do {
                return try await Background.run(call)
            } catch {
                return .failed(ErrorText.describe(error))
            }
        }
    }

    /// Remove the notice that Undo came too late for a message that did not
    /// leave: the removal of its account took it out of the Outbox first,
    /// and it is a draft again (`takeIn`).
    ///
    /// - Parameter returned: The outbox ids of the messages that came back.
    func forgetTooLate(for returned: [Int64]) {
        if let late = tooLateToUndo, returned.contains(late), notice == Self.alreadyOnItsWay {
            notice = nil
        }
    }

    /// Whether a queued message was taken back; a notice says why it was not.
    ///
    /// - Parameter answer: The core's answer.
    /// - Returns: `false` when it was too late or could not be asked.
    func tellWhetherCancelled(_ answer: TimedUndoAnswer) -> Bool {
        switch answer {
        case .cancelled(true), .reopened:
            return true
        case .cancelled(false), .draft, .batch, .notAsked:
            notice = Self.alreadyOnItsWay
            return false
        case .failed(let reason):
            notice = "Undo failed: \(reason)"
            return false
        }
    }
}
