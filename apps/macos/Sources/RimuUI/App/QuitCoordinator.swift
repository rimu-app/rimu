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
/// An ordinary quit that leaves a draft unsaved ends there: the app shows the
/// draft, starts again what was stopped by then, and the next quit tries
/// again. The Mac's own request goes on whatever became of the saves.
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
            Task { @MainActor in await self.carryOut(work) }
        case .preparing(let isHeld, let ends):
            stage = .preparing(isHeld: isHeld || holds, sessionEnds: ends || sessionEnds)
        }
        return holds ? .terminateLater : .terminateCancel
    }

    /// Save, send, save what was written while mail was sent, and stop; then
    /// save what was written meanwhile, until there is nothing, and quit
    /// without waiting for anything after that last look. An ordinary quit
    /// ends at a save that did not work out.
    ///
    /// - Parameter work: The steps.
    private func carryOut(_ work: QuitWork) async {
        guard goesOn(after: await work.save(), work) else {
            return
        }
        await work.send()
        guard goesOn(after: await work.save(), work) else {
            return
        }
        await work.stop()
        while work.hasUnsaved() {
            let preparation: QuitPreparation = await work.save()
            guard goesOn(after: preparation, work) else {
                work.resume()
                return
            }
            if preparation != .saved {
                // The session ends whatever is unsaved.
                break
            }
        }
        finish()
    }

    /// Whether the quit goes on after the saves. If not, the app stays: its
    /// drafts are shown, and the next request starts anew.
    ///
    /// - Parameters:
    ///   - preparation: How the saves ended.
    ///   - work: The steps.
    /// - Returns: `true` when everything is saved, or the session ends.
    private func goesOn(after preparation: QuitPreparation, _ work: QuitWork) -> Bool {
        let unsaved: [UUID]
        switch preparation {
        case .saved:
            return true
        case .failed(let editors), .timedOut(let editors):
            unsaved = editors
        }
        switch stage {
        case .preparing(_, sessionEnds: true):
            return true
        case .preparing(_, sessionEnds: false), .idle, .ready:
            stage = .idle
            work.stay(unsaved)
            return false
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
