import SwiftUI

/// The first line of a Trash list (Figma "Empty Trash row" in 662:95321):
/// what the Trash holds, "1,284 messages · 412 MB" (Caption, text/tertiary),
/// and the "Empty Trash…" link (Body Medium, text/accent) at the right; 30
/// high with padding 8/12/4/12. The link opens the confirmation.
struct EmptyTrashRow: View {
    /// The main window model.
    let model: AppModel
    /// The shown Trash.
    let scope: MailboxScope

    /// The text and the link.
    var body: some View {
        HStack(spacing: 0) {
            Text(contents)
                .font(Typography.caption)
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button {
                Task { await model.askToEmptyTrash(scope) }
            } label: {
                Text(DeletionText.emptyTrash)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textAccent)
                    .frame(height: Metrics.scaled(18))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
        .padding(.top, Metrics.scaled(8))
        .padding(.bottom, Metrics.scaled(4))
        .padding(.horizontal, Metrics.scaled(12))
        .task(id: model.trashContentsKey) { await model.loadTrashContents() }
    }

    /// What the Trash holds; empty until it is counted.
    private var contents: String {
        guard let contents = model.deletion.contents, contents.scope == scope else {
            return ""
        }
        return DeletionText.contents(messages: contents.messages, bytes: contents.bytes)
    }
}
