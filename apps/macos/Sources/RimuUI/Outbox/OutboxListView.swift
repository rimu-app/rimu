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
    let rightClicks: RowRightClicks<RowMenuSubject>
    /// The row VoiceOver is on; it follows the Outbox selection.
    @AccessibilityFocusState private var spokenRow: Int64?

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
                                accountIndex: model.sidebar.sections.count > 1 ? model.accountIndex(entry.accountId) : nil,
                                accountName: model.sidebar.sections.count > 1 ? accountName(entry.accountId) : nil,
                                outline: RowLook.outline(
                                    isCursor: model.outbox.selectedID == entry.id,
                                    listFocused: DevSnapshot.listFocusOverride
                                        ?? (model.listHasKeyboard && !model.suspendsWindowShortcuts),
                                    increasedContrast: DisplayContrast.shared.isIncreased)
                            )
                            .rowMenu(.outgoing(entry.id), clicks: rightClicks, ringed: model.rowMenuRing == .outgoing(entry.id))
                            .id(entry.id)
                            .onTapGesture {
                                focus.wrappedValue = .list
                                model.startActivating(.outgoing(entry.id))
                            }
                            .rowAccessibilityActions(model: model, subject: .outgoing(entry.id)) {
                                focus.wrappedValue = .list
                                let id: Int64 = entry.id
                                model.startActivating(.outgoing(id))
                            }
                            .accessibilityFocused($spokenRow, equals: entry.id)
                        }
                    }
                    .padding(.top, 8)
                    .padding(.horizontal, 8)
                }
                .onChange(of: model.outbox.selectedID) { _, id in
                    if let id {
                        proxy.scrollTo(id)
                    }
                    // VoiceOver reads the row selected; keyboard focus and scrolling are unchanged.
                    spokenRow = id
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(RowAccessibility.outboxLabel)
        }
    }

    /// The name of an account, which VoiceOver reads where a row shows its icon.
    ///
    /// - Parameter accountID: The account.
    /// - Returns: The name, or `nil` for an account no longer there.
    private func accountName(_ accountID: Int64) -> String? {
        model.sidebar.sections.first { $0.id == accountID }?.name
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
