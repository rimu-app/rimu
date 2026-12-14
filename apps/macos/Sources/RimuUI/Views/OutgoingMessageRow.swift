import RimuCore
import SwiftUI

/// A reply or forward still waiting to go out, as the last row of its
/// conversation's card (Figma "Outgoing message" 211:299): full width,
/// bg/window, a 1 pt border/subtle line on top, padding 10/16, 10 apart,
/// 45 high; the user's 24 pt avatar, "You" (Body Medium), the start of the
/// text (Body, text/tertiary, filling and truncating), the 14 pt status icon,
/// the status (Caption) and its links (Caption Medium, text/accent). The
/// status is read again every second, so "Sending in N s" counts down and
/// turns into "Sending…" when the undo window ends.
struct OutgoingMessageRow: View {
    /// The waiting message.
    let entry: OutboxEntry
    /// Who it is from (the user's own address), for the avatar.
    let sender: AvatarSender
    /// Whether the avatar has the sender's colour (sender avatars on), as
    /// the collapsed rows of the conversation.
    var coloredAvatar: Bool = false
    /// Whether it is the card's last row (its bottom corners follow the card).
    var isLast: Bool = true
    /// The row's status at a moment.
    let status: (Date) -> OutgoingRowStatus
    /// Carries out a link.
    let onLink: (OutgoingRowLink) -> Void

    /// The line on top and the row, redrawn on every whole second.
    var body: some View {
        TimelineView(.periodic(from: Self.wholeSecond(Date()), by: 1)) { context in
            row(status(context.date))
        }
        .background(
            Palette.window,
            in: UnevenRoundedRectangle(
                topLeadingRadius: 0, bottomLeadingRadius: isLast ? ReadingPaneView.cardRadius : 0,
                bottomTrailingRadius: isLast ? ReadingPaneView.cardRadius : 0, topTrailingRadius: 0, style: .continuous))
    }

    /// The 1 pt top line over the content row (45 in all).
    ///
    /// - Parameter status: The status now.
    /// - Returns: The row.
    private func row(_ status: OutgoingRowStatus) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
            HStack(spacing: 10) {
                SenderAvatar(
                    sender: sender, size: Metrics.scaled(24),
                    style: coloredAvatar ? .colored : .plain(MessageFromRow.initials(of: Self.youLabel)))
                Text(Self.youLabel)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .fixedSize()
                Text(Self.snippet(of: entry))
                    .font(Typography.body)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                IconView(status.icon, size: Metrics.scaled(14), color: OutboxRowView.color(status.tone))
                    .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
                Text(status.text)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .monospacedDigit()
                    .foregroundStyle(OutboxRowView.color(status.tone))
                    .lineLimit(1)
                    .fixedSize()
                ForEach(status.links, id: \.self) { link in
                    Button(link.title) { onLink(link) }
                        .buttonStyle(.plain)
                        .font(Typography.captionMedium)
                        .foregroundStyle(Palette.textAccent)
                        .fixedSize()
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 16)
            .frame(height: Metrics.scaled(44))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(Self.youLabel), \(Self.snippet(of: entry)), \(status.text)")
    }

    /// The sender text of the user's own messages.
    nonisolated static let youLabel: String = "You"

    /// The row's text: the first line of the message's start.
    ///
    /// - Parameter entry: The waiting message.
    /// - Returns: The line, or empty.
    nonisolated static func snippet(of entry: OutboxEntry) -> String {
        QuickReplyText.firstLine(of: entry.preview) ?? ""
    }

    /// A moment rounded down to its whole second, so the countdown changes
    /// when the seconds left (`notBefore` is whole seconds) do.
    ///
    /// - Parameter date: The moment.
    /// - Returns: The start of its second.
    static func wholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}
