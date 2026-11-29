import ShideCore
import SwiftUI

/// The Figma "Mail tab" screen (81:7631): no list; the reading pane across
/// the main area (bg/surface, padding 24/224/24/224, or 24/72/24/72 with the
/// thread panel open). The thread header, the thread strip (when the thread
/// has several messages) and 12 below it the one message in a card (radius
/// 10, border/subtle), then the reply buttons. The thread panel sits at the right.
struct MailTabView: View {
    /// The main window model.
    let model: AppModel
    /// The tab.
    let tab: MailTab

    /// The pane, and the thread panel when open.
    var body: some View {
        HStack(spacing: 0) {
            pane
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Palette.surface)
            if tab.isThreadPanelOpen && tab.hasThread {
                ThreadPanel(
                    messages: tab.thread,
                    currentID: tab.currentID,
                    ownAddresses: Set(model.sidebar.accounts.map { $0.email.lowercased() }),
                    onSelect: { id in Task { await model.showInTab(id) } }
                )
            }
        }
    }

    /// The side padding: 224, or 72 with the thread panel open.
    private var sidePadding: CGFloat {
        tab.isThreadPanelOpen && tab.hasThread ? 72 : 224
    }

    /// The scrolling pane for the tab's reader state.
    @ViewBuilder
    private var pane: some View {
        switch tab.reader.state {
        case .empty:
            EmptyView()
        case .loading(let row):
            scroll(row) {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
        case .thread(let row, let messages):
            scroll(row) {
                ForEach(messages) { message in
                    ExpandedMessageView(model: model, reader: tab.reader, message: message)
                }
            }
        case .failed(let row, let reason):
            scroll(row) {
                EmptyStateView(icon: .alert, title: "This conversation could not be shown", message: reason)
                    .frame(minHeight: 160)
            }
        }
    }

    /// Header, strip, the card around `content` and the reply buttons.
    ///
    /// - Parameters:
    ///   - row: The shown message.
    ///   - content: The card's content.
    /// - Returns: The scrolling pane.
    private func scroll<Content: View>(_ row: MessageRow, @ViewBuilder content: () -> Content) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                ThreadHeader(model: model, row: row)
                if tab.hasThread {
                    ThreadStrip(
                        index: tab.position,
                        count: tab.thread.count,
                        isPanelOpen: tab.isThreadPanelOpen,
                        onToggle: { Task { await model.perform(.toggleThreadPanel) } }
                    )
                    .padding(.bottom, 12)
                }
                VStack(alignment: .leading, spacing: 0) {
                    content()
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1)
                )
                ReplyActionsBar(model: model)
                    .padding(.top, 16)
            }
            .padding(.top, 24)
            .padding(.horizontal, sidePadding)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.automatic)
    }
}
