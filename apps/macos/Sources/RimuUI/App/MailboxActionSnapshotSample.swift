import RimuCore

/// Snapshot aid for the commands on a whole mailbox and for deleting for
/// good: carries one out as its menu would, on the data directory of the
/// snapshot run (use a copy).
@MainActor
enum MailboxActionSnapshotSample {
    /// The states `RIMU_SNAPSHOT_MAILBOX_ACTION` names.
    enum State: String, CaseIterable {
        /// "Mark All as Read" on the shown mailbox, for its toast.
        case markRead = "mark-read"
        /// The unified Trash with its first conversation open.
        case trash
        /// The same with the "Empty the Trash?" question.
        case emptyTrash = "empty-trash"
        /// The same with the "Delete this conversation for good?" question.
        case delete
        /// The first conversation deleted for good, for the toast.
        case deleted
    }

    /// Show the state `RIMU_SNAPSHOT_MAILBOX_ACTION` asks for, if any.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The main window model.
    static func apply(environment: [String: String], to model: AppModel) async {
        guard let state = environment["RIMU_SNAPSHOT_MAILBOX_ACTION"].flatMap(State.init(rawValue:)) else {
            return
        }
        switch state {
        case .markRead:
            if let scope = model.shownMailboxScope {
                await model.markAllRead(in: scope)
            }
        case .trash:
            await openTrash(in: model)
        case .emptyTrash:
            await openTrash(in: model)
            await model.askToEmptyTrash(.smart(.trash))
        case .delete:
            await openTrash(in: model)
            await model.perform(.trash)
        case .deleted:
            await openTrash(in: model)
            await model.perform(.trash)
            if let request = model.deletionRequest(in: model.mainWindow) {
                await model.confirmDeletion(request)
            }
        }
    }

    /// Show the unified Trash and open its first conversation.
    ///
    /// - Parameter model: The main window model.
    private static func openTrash(in model: AppModel) async {
        await model.select(.smart(.trash))
        if let first = model.list.rows.first {
            await model.open(first.id)
        }
    }
}
