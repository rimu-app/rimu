import Foundation

/// Development aid: questions about open drafts, for a picture. Everything
/// is in memory; no draft is opened and nothing is removed.
///
/// `RIMU_SNAPSHOT_REMOVE_DIALOG=1` (with `RIMU_SNAPSHOT_SETTINGS=accounts`)
/// opens the Remove dialog for the first account; `draft` opens it as with
/// a draft of that account open.
@MainActor
enum DialogSnapshotSample {
    /// The subject of the draft the questions name.
    private static let subject: String = "Q1 roadmap review"

    /// Open the Remove dialog the environment asks for.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func applyRemoval(environment: [String: String], to model: AppModel) {
        guard let state = environment["RIMU_SNAPSHOT_REMOVE_DIALOG"], let first = model.sidebar.accounts.first else {
            return
        }
        switch state {
        case "1":
            model.askToRemove(first.id)
        case "draft":
            var request: RemovalRequest = model.removalRequest(for: first.id)
            request.drafts = [RemovalRequest.Draft(id: UUID(), subject: subject)]
            model.settings.askToRemove(request)
        default:
            // Any other text is no state of this dialog: a mistyped variable.
            break
        }
    }
}
