import SwiftUI

/// What the compose title bar says about the draft at its right end. Pure.
struct ComposeStatus: Equatable {
    /// What a line is about, which sets its colour.
    enum Kind: CaseIterable {
        /// A send or save error.
        case error
        /// A note about an attachment.
        case notice
        /// "Saved 09:51".
        case saved

        /// The line's colour: status/danger, status/warning or text/tertiary.
        var color: Color {
            switch self {
            case .error:
                return Palette.danger
            case .notice:
                return Palette.warning
            case .saved:
                return Palette.textTertiary
            }
        }
    }

    /// One thing it says.
    struct Line: Equatable {
        /// What it is about.
        let kind: Kind
        /// The text; a note can have several lines of its own.
        let text: String
    }

    /// What it says, at most two things: there is room for two lines.
    let lines: [Line]

    /// Decide what to say. Outside Zen the bottom bar has the error
    /// (`ComposeBottomBar.errorText`), and only a save error that the send
    /// error keeps out of there comes here. Zen has no bottom bar: both
    /// come here, on one line. The note about an attachment follows them,
    /// and "Saved" shows when there is nothing else to say.
    ///
    /// - Parameters:
    ///   - sendError: Why the message could not be sent, if it could not.
    ///   - saveError: Why the draft could not be saved, if it could not.
    ///   - attachmentNotice: A note about an attachment, if there is one.
    ///   - savedText: "Saved 09:51" once the draft has been saved.
    ///   - isZen: Whether the window is in Zen.
    init(sendError: String?, saveError: String?, attachmentNotice: String?, savedText: String?, isZen: Bool) {
        var errors: [String] = [sendError, saveError].compactMap { $0 }
        if !isZen {
            errors.removeFirst(min(1, errors.count))
        }
        var lines: [Line] = []
        if !errors.isEmpty {
            lines.append(Line(kind: .error, text: errors.joined(separator: " ")))
        }
        // A Send held back for a missing file says the same as the note.
        if let attachmentNotice, !(isZen && attachmentNotice == sendError) {
            lines.append(Line(kind: .notice, text: attachmentNotice))
        }
        if lines.isEmpty, let savedText {
            lines.append(Line(kind: .saved, text: savedText))
        }
        self.lines = lines
    }

    /// Everything it says, one below the other; empty for nothing.
    var text: String {
        lines.map(\.text).joined(separator: "\n")
    }

    /// The tooltip: all of an error or a note, which can be cut off; empty for none.
    var tooltip: String {
        lines.contains { $0.kind != .saved } ? text : ""
    }
}

/// The compose title bar's status (Caption, right aligned): one thing takes
/// up to two lines, two things take one each.
struct ComposeStatusView: View {
    /// What it says.
    let status: ComposeStatus

    /// The lines.
    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            ForEach(status.lines, id: \.kind) { line in
                Text(status.lines.count > 1 ? line.text.replacingOccurrences(of: "\n", with: " ") : line.text)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(line.kind.color)
                    .lineLimit(status.lines.count > 1 ? 1 : 2)
                    .multilineTextAlignment(.trailing)
            }
        }
        .help(status.tooltip)
    }
}
