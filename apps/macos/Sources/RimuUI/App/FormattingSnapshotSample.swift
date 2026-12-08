import Foundation

/// The sample for a snapshot run of the compose window's formatting toolbar
/// and styled Markdown (the Figma "Compose, formatting toolbar" frames).
@MainActor
enum FormattingSnapshotSample {
    /// The frame's message: a list with bold, code and italic, a heading and a table.
    static let markdown: String = """
        Hi Anna,

        Thanks, the invoice looks right. Two small things:

        - Can you add the **PO number** (`PO-4471`) to the header?
        - The timesheet says *38.5 h*, the invoice says 38 h.

        ## Hours

        | Week | Timesheet | Invoice |
        | ---- | --------- | ------- |
        | 47   | 20.0      | 20      |
        | 48   | 18.5      | 18      |

        I'll pay as soon as the corrected copy arrives.
        """

    /// Open a compose window with the frame's subject, recipient and text.
    /// Nothing is sent; the draft saves itself like any other (use a copy of
    /// the data directory).
    ///
    /// - Parameters:
    ///   - model: The window model.
    ///   - preview: Whether to turn the preview on (the rendered table beside the source).
    static func openCompose(in model: AppModel, preview: Bool = false) {
        model.composeNew()
        guard let compose = model.compose.models.values.first else {
            return
        }
        compose.draft.to = "Anna Petrova <anna@example.org>"
        compose.setSubject("Re: Invoice #2026-114 for November")
        compose.setMarkdown(markdown)
        if preview {
            _ = compose.handle(.togglePreview)
        }
    }
}
