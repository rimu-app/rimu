import Foundation

/// The undo steps of a message's text. As it is, a step ends with the event
/// that made it. With `spansEvents` a step lasts from the first edit to
/// `closeStep()`, as Vim mode needs it for a stay in Insert.
///
/// AppKit's text view registers undo work and names steps on its own, which
/// an undo manager without a step per event refuses by an exception: here
/// such work opens a step, and a name without a step is dropped.
final class EditorUndoManager: UndoManager {
    /// Whether steps last until `closeStep()`.
    var spansEvents: Bool = false {
        didSet {
            guard spansEvents != oldValue else {
                return
            }
            closeStep()
            while groupingLevel > 0 {
                endUndoGrouping()
            }
            groupsByEvent = !spansEvents
        }
    }

    /// Whether a step is open that `openStep()` began.
    private var hasOpenStep: Bool = false

    /// Begin a step, unless one is open or steps follow the events. Only work
    /// to undo begins one: a step without any would still count as one.
    private func openStep() {
        guard spansEvents, groupingLevel == 0, !isUndoing, !isRedoing else {
            return
        }
        beginUndoGrouping()
        hasOpenStep = true
    }

    /// End the step that is open, if any.
    func closeStep() {
        guard hasOpenStep else {
            return
        }
        hasOpenStep = false
        if groupingLevel > 0 {
            endUndoGrouping()
        }
    }

    /// Undo the last step, the open one included.
    override func undo() {
        closeStep()
        super.undo()
    }

    /// Repeat the step undone last.
    override func redo() {
        closeStep()
        super.redo()
    }

    /// Forget every step.
    override func removeAllActions() {
        closeStep()
        super.removeAllActions()
    }

    /// Name the step for the Edit menu.
    ///
    /// - Parameter actionName: The name.
    override func setActionName(_ actionName: String) {
        if groupsByEvent || groupingLevel > 0 {
            super.setActionName(actionName)
        }
    }

    /// Register work for undo, in a step.
    ///
    /// - Parameters:
    ///   - target: Who does it.
    ///   - selector: How.
    ///   - anObject: Its argument.
    override func registerUndo(withTarget target: Any, selector: Selector, object anObject: Any?) {
        openStep()
        super.registerUndo(withTarget: target, selector: selector, object: anObject)
    }

    /// Prepare to register a call for undo, in a step.
    ///
    /// - Parameter target: Who gets the call.
    /// - Returns: What to send the call to.
    override func prepare(withInvocationTarget target: Any) -> Any {
        openStep()
        return super.prepare(withInvocationTarget: target)
    }
}
