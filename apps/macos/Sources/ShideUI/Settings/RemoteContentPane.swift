import SwiftUI

/// The Remote content pane (Figma 121:9449): "Blocked by default. Trackers
/// are always blocked." (Body, text/secondary), the row "Update the tracker
/// list automatically" (`TrackerListRow`), "ALWAYS LOAD FOR", then the
/// senders whose remote content always loads in a bordered list (radius 10,
/// 1 pt border/subtle), each with "Remove"; "No senders" (Body,
/// text/tertiary) when there are none. Remove applies at once and offers undo;
/// a removal that fails shows the Danger banner under the title.
struct RemoteContentPane: View {
    /// The window model (removal and undo).
    let model: AppModel
    /// The senders.
    let senders: RemoteSendersModel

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
                .frame(height: 18)
            TrackerListRow(model: model, privacy: model.privacy)
            Text("ALWAYS LOAD FOR")
                .font(Typography.section)
                .tracking(Typography.sectionTracking)
                .foregroundStyle(Palette.textTertiary)
                .frame(height: 14)
            if senders.addresses.isEmpty {
                Text("No senders")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: 18)
            } else {
                list
            }
        }
        .task { await senders.load() }
    }

    /// The bordered list, rows divided by 1 pt border/subtle lines.
    private var list: some View {
        VStack(spacing: 0) {
            ForEach(Array(senders.addresses.enumerated()), id: \.element) { index, address in
                RemoteSenderRow(address: address, isLast: index == senders.addresses.count - 1) {
                    Task { await model.removeRemoteSender(address) }
                }
            }
        }
        .frame(width: 616)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
    }
}

/// A sender row: padding 10/14/10/12, 10 apart; the address (Body,
/// text/primary, filling) and "Remove" (Body Medium, text/accent); a 1 pt
/// bottom border/subtle except on the last row.
struct RemoteSenderRow: View {
    /// The sender's address.
    let address: String
    /// Whether it is the last row (no divider).
    let isLast: Bool
    /// Removes the sender's rule.
    let onRemove: () -> Void

    /// The row.
    var body: some View {
        HStack(spacing: 10) {
            Text(address)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 18)
            Button(action: onRemove) {
                Text("Remove")
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textAccent)
                    .frame(height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(address)")
        }
        .padding(.top, 10)
        .padding(.trailing, 14)
        .padding(.bottom, isLast ? 10 : 11)
        .padding(.leading, 12)
        .overlay(alignment: .bottom) {
            if !isLast {
                Rectangle().fill(Palette.borderSubtle).frame(height: 1)
            }
        }
    }
}
