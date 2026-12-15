import Foundation
import RimuCore

/// Development aid for photographing "Save All…" (Figma "38 · Save all
/// attachments"): `RIMU_SNAPSHOT_SAVE_ALL=<folder>` saves the open
/// message's attachments into that folder without asking, so the picture
/// has the toast (use `RIMU_SNAPSHOT_KEYS=j` and `RIMU_SNAPSHOT_SETTLE=1`).
@MainActor
enum SaveAllSnapshotSample {
    /// Save the open message's attachments where the environment says.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) async {
        guard let path = environment["RIMU_SNAPSHOT_SAVE_ALL"], !path.isEmpty,
            let target = model.openMessageAttachments
        else {
            return
        }
        await model.saveAllAttachments(
            from: .message(target.id), attachments: target.attachments, to: URL(fileURLWithPath: path, isDirectory: true))
    }
}
