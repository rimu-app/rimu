import RimuCore
import SwiftUI

/// The message list while the Outbox is shown (Figma "Outbox" 149:14972):
/// padding 8/8/0/8; while offline the Info banner "You are offline" (icon
/// cloud-off, no action) with 8 below it; one Outbox row per waiting
/// message, newest first, all accounts together; "Nothing waiting to send"
/// when empty.
struct OutboxListView: View {
    /// The main window model.
    let model: AppModel
    /// The window's focus, so clicking the list gives it the keyboard.
    var focus: FocusState<PaneFocus?>.Binding
    /// Finds the row under a right-click, for the "Cancel send" menu.
    let rightClicks: RowRightClicks

    /// The offline banner's text.
    static let offlineBanner: BannerContent = BannerContent(
        kind: .info, title: "You are offline", detail: "Mail goes out when the connection returns.", action: "")

    /// Banner and rows, or the empty text.
    var body: some View {
        let entries: [OutboxEntry] = model.outbox.entries
        if entries.isEmpty {
            OutboxEmptyText()
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if model.isOffline {
                            StatusBanner(content: Self.offlineBanner, icon: .cloudOff)
                            Color.clear.frame(height: 8)
                        }
                        ForEach(entries, id: \.id) { entry in
                            OutboxRowView(
                                entry: entry,
                                summary: model.outbox.summaries[entry.id],
                                phase: model.outboxPhase(entry),
                                isSelected: model.outbox.selectedID == entry.id,
                                accountIndex: model.sidebar.sections.count > 1 ? model.accountIndex(entry.accountId) : nil
                            )
                            .rowMenu(.outgoing(entry.id), clicks: rightClicks, ringed: model.rowMenuRing == .outgoing(entry.id))
                            .id(entry.id)
                            .onTapGesture {
                                focus.wrappedValue = .list
                                model.outbox.select(entry.id)
                            }
                        }
                    }
                    .padding(.top, 8)
                    .padding(.horizontal, 8)
                }
                .onChange(of: model.outbox.selectedID) { _, id in
                    if let id {
                        proxy.scrollTo(id)
                    }
                }
            }
        }
    }
}

/// "Nothing waiting to send" for an empty Outbox (Body, text/tertiary, centred).
struct OutboxEmptyText: View {
    /// The text.
    var body: some View {
        Text("Nothing waiting to send")
            .font(Typography.body)
            .foregroundStyle(Palette.textTertiary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
