import ShideCore
import SwiftUI

/// The reading pane: header, remote content note and the message body.
///
/// A seam for threads: once the core returns conversations, this shows a
/// stack of messages with older ones collapsed.
struct ReadingPaneView: View {
    /// The main window model.
    let model: AppModel

    /// The state-dependent content on the surface colour.
    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Palette.surface)
    }

    /// The pane for each reader state.
    @ViewBuilder
    private var content: some View {
        switch model.reader.state {
        case .empty:
            EmptyStateView(
                systemImage: "envelope.open",
                title: "No message selected",
                message: model.list.rows.isEmpty ? nil : "Press J or K to move through the list."
            )
        case .loading(let row):
            VStack(alignment: .leading, spacing: 16) {
                ReadingHeader(model: model, row: row)
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
            }
            .padding(24)
        case .loaded(let row, let body):
            VStack(alignment: .leading, spacing: 12) {
                ReadingHeader(model: model, row: row)
                    .padding([.horizontal, .top], 24)
                if body.hasRemoteContent && !model.reader.remoteAllowed.contains(row.id) {
                    RemoteContentBar {
                        Task { await model.reader.loadRemoteContent() }
                    }
                    .padding(.horizontal, 24)
                }
                Divider()
                    .overlay(Palette.borderSubtle)
                MessageWebView(document: body.document, messageID: row.id, loader: model.reader.inlineImageLoader)
            }
        case .failed(let row, let reason):
            VStack(alignment: .leading, spacing: 16) {
                ReadingHeader(model: model, row: row)
                EmptyStateView(
                    systemImage: "exclamationmark.triangle",
                    title: "This message could not be shown",
                    message: reason
                )
            }
            .padding(24)
        }
    }
}
