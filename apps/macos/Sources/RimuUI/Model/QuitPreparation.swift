import Foundation

/// How the saves before a quit ended.
enum QuitPreparation: Equatable, Sendable {
    /// Every draft worth keeping is saved.
    case saved
    /// A draft could not be saved; its editor says why. The editors with
    /// something unsaved, the failed ones first.
    case failed([UUID])
    /// A save was not over in time. The editors it was for.
    case timedOut([UUID])

    /// The outcome of several editors' saves together: a failure counts
    /// for more than a save that is not over.
    ///
    /// - Parameter editors: Each editor with how its own save ended, in order.
    /// - Returns: The outcome.
    static func of(_ editors: [(id: UUID, outcome: DraftOutcome)]) -> QuitPreparation {
        let failed: [UUID] = editors.filter { $0.outcome == .failed }.map(\.id)
        let late: [UUID] = editors.filter { $0.outcome == .timedOut }.map(\.id)
        if !failed.isEmpty {
            return .failed(failed + late)
        }
        return late.isEmpty ? .saved : .timedOut(late)
    }

    /// How one editor's save ended.
    enum DraftOutcome: Equatable, Sendable {
        /// What it holds is saved, or is not worth saving.
        case saved
        /// It could not be saved.
        case failed
        /// It was not over in time.
        case timedOut
    }
}

/// What the app does around a quit, step by step (`QuitCoordinator` decides
/// which of them happen).
struct QuitWork {
    /// Save the open drafts, within a time limit.
    let save: @MainActor () async -> QuitPreparation
    /// Send the mail that waits in the Outbox.
    let send: @MainActor () async -> Void
    /// Stop what runs in the background. The app is not usable after it, until `resume`.
    let stop: @MainActor () async -> Void
    /// Whether something was written since the last save. Asked right before
    /// the app ends, with nothing in between that could change the answer.
    let hasUnsaved: @MainActor () -> Bool
    /// The app stays after all: start again what `stop` stopped, without waiting for it.
    let resume: @MainActor () -> Void
    /// The app stays because of these editors: show them.
    let stay: @MainActor ([UUID]) -> Void
}
