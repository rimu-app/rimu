import Foundation

/// Development snapshots of the translation note (see `DevSnapshot`):
/// `RIMU_SNAPSHOT_TRANSLATION=translate` presses the note's first link on
/// the shown message and waits for the result; `downloading`, `translating`
/// and `failed` show the note in that state, in memory only; `menu` opens
/// the chevron's menu of a note that shares the remote content note's line.
@MainActor
enum TranslationSnapshotSample {
    /// Apply the state the environment asks for (after the keys).
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) async {
        guard let state = environment["RIMU_SNAPSHOT_TRANSLATION"],
            let message = model.reader.state.messages.last(where: { $0.isExpanded && $0.translatable != nil }),
            let translatable = message.translatable
        else {
            return
        }
        switch state {
        case "translate":
            guard let action = model.translationNote(for: message)?.links.first?.action else {
                return
            }
            await model.translation(action, messageID: message.id, in: model.reader)
        case "downloading":
            model.translation.downloads[translatable.language] = .running(doneBytes: 12_000_000, totalBytes: 31_000_000)
        case "failed":
            model.translation.downloads[translatable.language] = .failed
        case "translating":
            model.reader.showTranslatingForSnapshot(message.id)
        case "menu":
            model.reader.toggleTranslationMenu(for: message.id)
        default:
            // Any other value: the note stays as it is.
            break
        }
    }
}
