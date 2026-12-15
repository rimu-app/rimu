import Foundation
import RimuCore

/// Development aid for photographing "Save message and show original"
/// (Figma "37 · Save message and show original"); the windows it opens are
/// saved with the other windows.
///
/// - `RIMU_SNAPSHOT_MESSAGE_FILE=<path>` opens an .eml file in a message
///   window, as "Open With" does.
/// - `RIMU_SNAPSHOT_SOURCE=headers` (or `raw`) opens the source window of
///   that file's message, else of the open message
///   (`RIMU_SNAPSHOT_KEYS=j`), on that view.
@MainActor
enum SourceSnapshotSample {
    /// Open what the environment asks for.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - model: The window model.
    static func apply(environment: [String: String], to model: AppModel) async {
        var message: MessageRow? = model.reader.state.row
        if let path = environment["RIMU_SNAPSHOT_MESSAGE_FILE"], !path.isEmpty {
            await model.openMessageFile(URL(fileURLWithPath: path))
            message = model.messageWindows.windows.last?.reader.state.row ?? message
        }
        guard let name = environment["RIMU_SNAPSHOT_SOURCE"], let view = MessageSourceView(rawValue: name),
            let message
        else {
            return
        }
        await model.showSource(of: message, view: view)
    }
}
