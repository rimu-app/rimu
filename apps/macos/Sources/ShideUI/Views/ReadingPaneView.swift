import ShideCore
import SwiftUI

/// The reading pane, after the Figma "Reading pane": bg/surface, padding 24
/// top and 40 at the sides; the thread header, then the message in a card
/// (radius 10, border/subtle) with its From row, remote content note, body
/// and attachments, then the reply buttons.
///
/// A seam for threads: once the core returns conversations, the card holds
/// collapsed older messages above the expanded one.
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
                icon: .mail,
                title: "No message selected",
                message: model.list.rows.isEmpty ? nil : "Press J or K to move through the list."
            )
        case .loading(let row):
            pane(row) {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .loaded(let row, let body):
            pane(row) {
                if body.hasRemoteContent && !model.reader.remoteAllowed.contains(row.id) {
                    RemoteContentBar {
                        Task { await model.reader.loadRemoteContent() }
                    }
                }
                MessageWebView(document: body.document, messageID: row.id, loader: model.reader.inlineImageLoader)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let attachments = model.reader.details?.attachments, !attachments.isEmpty {
                    AttachmentsRow(attachments: attachments)
                }
            }
        case .failed(let row, let reason):
            pane(row) {
                EmptyStateView(icon: .alert, title: "This message could not be shown", message: reason)
            }
        }
    }

    /// The thread header, the message card around `content`, and the reply buttons.
    ///
    /// - Parameters:
    ///   - row: The message.
    ///   - content: The card content under the From row.
    /// - Returns: The pane.
    private func pane<Content: View>(_ row: MessageRow, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ThreadHeader(model: model, row: row)
            VStack(alignment: .leading, spacing: 16) {
                MessageFromRow(model: model, row: row, details: model.reader.details)
                content()
            }
            .padding(.top, 16)
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            .frame(maxHeight: .infinity, alignment: .top)
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
            ReplyActionsBar(model: model)
                .padding(.top, 16)
        }
        .padding(.top, 24)
        .padding(.horizontal, 40)
        .padding(.bottom, 24)
    }
}
