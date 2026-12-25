import AppKit
import Carbon

/// Who asks the app to quit.
enum QuitRequest: CaseIterable, Equatable {
    /// The user or another app: `⌘Q`, the Dock, the last window closed, an update.
    case ordinary
    /// The Mac: the user logs out, restarts or shuts down. Refusing stops that.
    case sessionEnds

    /// Read the request from the Apple event being handled.
    ///
    /// - Parameter event: The current event; `nil` when the quit came from
    ///   inside the app. A quit event of the login window names its reason.
    init(event: NSAppleEventDescriptor?) {
        guard let event, event.eventClass == AEEventClass(kCoreEventClass), event.eventID == AEEventID(kAEQuitApplication),
            let reason = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        else {
            self = .ordinary
            return
        }
        switch Int(reason.enumCodeValue) {
        case Int(kAELogOut), Int(kAEReallyLogOut), Int(kAEShutDown), Int(kAERestart), Int(kAEShowRestartDialog),
            Int(kAEShowShutdownDialog):
            self = .sessionEnds
        default:
            // Deliberate fallback: the reason is an open set of codes; any other ("quit all") can be refused for a moment.
            self = .ordinary
        }
    }
}

/// Lets drafts save and waiting mail go out before the app quits.
///
/// AppKit offers two ways to wait. `.terminateLater` holds the quit until a
/// reply, with the run loop in the modal panel mode. Main-actor tasks do run
/// in that mode, but only when the quit was not itself asked for from one:
/// the main queue never starts a block inside another, so the saves would
/// wait for the quit and the quit for the saves. `.terminateCancel` refuses
/// the quit and asks again when done; it always works, but at the end of a
/// session it stops the logout, restart or shutdown.
///
/// So an ordinary quit, which can come from anywhere, is refused and asked
/// again, and the Mac's own request, an Apple event taken by the event loop,
/// is held. Only behind a modal dialog, which may have been opened from a
/// main-actor task, it is refused too.
///
/// An ordinary quit that leaves a draft unsaved asks about it, one draft
/// after another: go on without it, save it again, or stay. Going on without
/// it is about what the draft held then: a later change is saved, or asked
/// about again (`QuitVersion`). When the user
/// stays, the app shows the drafts, starts again what was stopped by then,
/// and the next quit starts anew. The Mac's own request goes on whatever
/// became of the saves; it asks nothing, and answers a question that is open.
@MainActor
final class QuitCoordinator {
    /// How far the quit is.
    private enum Stage {
        /// Nobody asked.
        case idle
        /// Saving and sending; `isHeld` when AppKit waits for the reply,
        /// `sessionEnds` when the Mac asked, so the app quits whatever is unsaved.
        case preparing(isHeld: Bool, sessionEnds: Bool)
        /// Everything is saved: the next quit goes through.
        case ready
    }

    /// How far the quit is.
    private var stage: Stage = .idle
    /// Tells AppKit to go on with the quit it holds.
    private let allowTermination: @MainActor () -> Void
    /// Asks AppKit to quit again.
    private let quitAgain: @MainActor () -> Void

    /// Create a coordinator.
    ///
    /// - Parameters:
    ///   - allowTermination: Tells AppKit to go on with the quit it holds.
    ///   - quitAgain: Asks AppKit to quit again.
    init(
        allowTermination: @escaping @MainActor () -> Void = { NSApp.reply(toApplicationShouldTerminate: true) },
        quitAgain: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }
    ) {
        self.allowTermination = allowTermination
        self.quitAgain = quitAgain
    }

    /// Answer a request to quit, starting the work with the first one.
    ///
    /// - Parameters:
    ///   - request: Who asks.
    ///   - isModal: Whether a modal dialog is open.
    ///   - work: The steps of the quit; `nil` when there is nothing to wait for.
    /// - Returns: `.terminateNow` when all is done, `.terminateLater` to
    ///   hold the quit, `.terminateCancel` to refuse it and quit later.
    func answer(
        _ request: QuitRequest, isModal: Bool, work: QuitWork?
    ) -> NSApplication.TerminateReply {
        guard let work else {
            return .terminateNow
        }
        let sessionEnds: Bool
        switch request {
        case .ordinary:
            sessionEnds = false
        case .sessionEnds:
            sessionEnds = true
        }
        let holds: Bool = sessionEnds && !isModal
        switch stage {
        case .ready:
            return .terminateNow
        case .idle:
            stage = .preparing(isHeld: holds, sessionEnds: sessionEnds)
            // Not in the task: a file being read can fail before that runs.
            work.begin()
            Task { @MainActor in await self.carryOut(work) }
        case .preparing(let isHeld, let ends):
            stage = .preparing(isHeld: isHeld || holds, sessionEnds: ends || sessionEnds)
            if ends || sessionEnds {
                work.dropQuestion()
            } else {
                work.showQuestion()
            }
        }
        return holds ? .terminateLater : .terminateCancel
    }

    /// Save, send, save what was written while mail was sent, and stop; then
    /// save what was written meanwhile, until there is nothing, and quit
    /// without waiting for anything after that last look. An ordinary quit
    /// ends where the user cancels it.
    ///
    /// - Parameter work: The steps.
    private func carryOut(_ work: QuitWork) async {
        var givenUp: [UUID: QuitVersion] = [:]
        guard await saveOrAsk(work, without: &givenUp) != nil else {
            return
        }
        await work.send()
        guard await saveOrAsk(work, without: &givenUp) != nil else {
            return
        }
        await work.stop()
        while work.hasUnsaved(givenUp) {
            guard let unsaved = await saveOrAsk(work, without: &givenUp) else {
                work.resume()
                return
            }
            // The session ends whatever is unsaved: it was tried.
            for editor in unsaved {
                givenUp[editor] = work.version(editor)
            }
        }
        finish()
    }

    /// Whether the session ends, which nothing may keep waiting.
    private var sessionEnds: Bool {
        switch stage {
        case .preparing(_, let ends):
            return ends
        case .idle, .ready:
            return false
        }
    }

    /// Save, and ask about what is not saved until everything is, or the
    /// user quits without it. If the user cancels, the app stays: its drafts
    /// are shown, and the next request starts anew.
    ///
    /// - Parameters:
    ///   - work: The steps.
    ///   - givenUp: What the user quits without: the editors, with what each
    ///     held when they were asked. More are added.
    /// - Returns: What is unsaved as the quit goes on, which is something
    ///   only when the session ends; `nil` when the app stays.
    private func saveOrAsk(_ work: QuitWork, without givenUp: inout [UUID: QuitVersion]) async -> [UUID]? {
        while true {
            let unsaved: [UUID] = await work.save(givenUp).unsaved
            if unsaved.isEmpty || sessionEnds {
                return unsaved
            }
            var answered: Set<UUID> = []
            asking: for editor in unsaved {
                let version: QuitVersion? = work.version(editor)
                let answer: QuitAnswer = await work.ask(editor)
                if sessionEnds {
                    return unsaved
                }
                switch answer {
                case .quitAnyway:
                    givenUp[editor] = version
                    answered.insert(editor)
                case .tryAgain:
                    break asking
                case .cancel:
                    stage = .idle
                    work.stay(unsaved.filter { !answered.contains($0) })
                    return nil
                }
            }
        }
    }

    /// Everything is saved: let the held quit go on, or quit again.
    private func finish() {
        let isHeld: Bool
        switch stage {
        case .preparing(let held, _):
            isHeld = held
        case .idle, .ready:
            isHeld = false
        }
        stage = .ready
        if isHeld {
            allowTermination()
        } else {
            quitAgain()
        }
    }
}
