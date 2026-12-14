import SwiftUI

/// The Remote content pane (Figma 121:9449): "Blocked by default. Trackers
/// are always blocked." (Body, text/secondary), the row "Update the tracker
/// list automatically" (`TrackerListRow`), "ALWAYS LOAD FOR", then the
/// senders whose remote content always loads, A to Z, in a bordered list
/// (radius 10, 1 pt border/subtle), each with "Remove"; "No senders" (Body,
/// text/tertiary) when there are none. Above 8 senders the "Filter senders"
/// field sits 8 above the list (236:31912), which then shows the matches or
/// "No matches" (236:32104); the text is forgotten when the pane closes.
/// Remove applies at once and offers undo, keeping the filter; a removal
/// that fails shows the Danger banner under the title.
struct RemoteContentPane: View {
    /// The window model (removal and undo).
    let model: AppModel
    /// The senders.
    @Bindable var senders: RemoteSendersModel

    /// The pane.
    var body: some View {
        SettingsPanel(title: SettingsPane.remoteContent.title) {
            if let banner = senders.removalFailureBanner {
                StatusBanner(content: banner) {
                    Task { await model.retryRemoteSenderRemoval() }
                }
            }
            Text("Blocked by default. Trackers are always blocked.")
                .font(Typography.body)
                .foregroundStyle(Palette.textSecondary)
                .frame(height: Metrics.scaled(18))
            TrackerListRow(model: model, privacy: model.privacy)
            Text("ALWAYS LOAD FOR")
                .font(Typography.section)
                .tracking(Typography.sectionTracking)
                .foregroundStyle(Palette.textTertiary)
                .frame(height: Metrics.scaled(14))
            if senders.addresses.isEmpty && !senders.showsFilterField {
                Text("No senders")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: Metrics.scaled(18))
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if senders.showsFilterField {
                        SendersFilterField(text: $senders.filterText, focusToken: senders.filterFocusToken)
                    }
                    list
                }
            }
        }
        .task { await senders.load() }
        .onDisappear { senders.paneClosed() }
    }

    /// The bordered list of the matching senders, rows divided by 1 pt
    /// border/subtle lines, or the "No matches" row.
    private var list: some View {
        let visible: [String] = senders.visibleAddresses
        return VStack(spacing: 0) {
            if visible.isEmpty {
                RemoteSenderNoMatchesRow()
            }
            ForEach(Array(visible.enumerated()), id: \.element) { index, address in
                RemoteSenderRow(address: address, isLast: index == visible.count - 1) {
                    Task { await model.removeRemoteSender(address) }
                }
            }
        }
        .frame(width: 616)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
    }
}
