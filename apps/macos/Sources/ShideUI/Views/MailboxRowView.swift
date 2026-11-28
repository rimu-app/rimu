import ShideCore
import SwiftUI

/// One mailbox in the sidebar: symbol, name and a quiet unread count.
struct MailboxRowView: View {
    /// The mailbox.
    let mailbox: MailboxInfo

    /// Label plus trailing count (hidden at zero; no badge).
    var body: some View {
        HStack(spacing: 6) {
            Label(MailboxOrdering.displayName(of: mailbox), systemImage: MailboxOrdering.symbolName(of: mailbox))
                .font(Typography.body)
                .lineLimit(1)
            Spacer(minLength: 4)
            if mailbox.unread > 0 {
                Text("\(mailbox.unread)")
                    .font(Typography.caption)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textTertiary)
                    .accessibilityLabel("\(mailbox.unread) unread")
            }
        }
    }
}
