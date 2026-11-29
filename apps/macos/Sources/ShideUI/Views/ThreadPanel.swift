import ShideCore
import SwiftUI

/// The Figma "Thread panel" (81:8150) at the right of a mail tab: 320 wide,
/// bg/window, a 1 pt left border/subtle, padding 12/8/0/8. A header
/// ("Thread · 5 messages"), one row per message (oldest first; the shown one
/// selected), then a footer with the n and p keys.
struct ThreadPanel: View {
    /// The thread's messages, oldest first.
    let messages: [MessageRow]
    /// The message the tab shows.
    let currentID: UInt64
    /// The user's own addresses, lower-cased (their messages read "You").
    let ownAddresses: Set<String>
    /// Shows a message in the tab.
    let onSelect: (UInt64) -> Void

    /// Header, rows and footer.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Self.headerText(count: messages.count))
                .font(Typography.section)
                .tracking(Typography.sectionTracking)
                .foregroundStyle(Palette.textTertiary)
                .frame(height: 14)
                .padding(.trailing, 12)
                .padding(.bottom, 8)
                .padding(.leading, 12)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(messages, id: \.id) { message in
                        ThreadPanelRow(
                            sender: Self.sender(of: message, ownAddresses: ownAddresses),
                            date: MessageFormatting.listDate(message.date),
                            snippet: message.preview,
                            isCurrent: message.id == currentID,
                            action: { onSelect(message.id) }
                        )
                    }
                }
            }
            .scrollIndicators(.never)
            Spacer(minLength: 0)
            footer
        }
        .padding(.top, 12)
        .padding(.horizontal, 8)
        .frame(width: 320)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Palette.window)
        .overlay(alignment: .leading) {
            Rectangle().fill(Palette.borderSubtle).frame(width: 1)
        }
    }

    /// The n / p footer: padding 10/0/12/12, 12 apart.
    private var footer: some View {
        HStack(spacing: 12) {
            keyHint("n", "next")
            keyHint("p", "previous")
        }
        .padding(.top, 10)
        .padding(.bottom, 12)
        .padding(.leading, 12)
    }

    /// A keycap with its word (Caption, text/tertiary), 5 apart.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - label: What it does.
    /// - Returns: The hint.
    private func keyHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Keycap(text: key)
            Text(label)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
        }
    }

    /// "Thread · 5 messages".
    ///
    /// - Parameter count: Messages in the thread.
    /// - Returns: The header text.
    static func headerText(count: Int) -> String {
        "Thread · \(count) messages"
    }

    /// The sender shown in a row: "You" for the user's own messages.
    ///
    /// - Parameters:
    ///   - message: The message.
    ///   - ownAddresses: The user's addresses, lower-cased.
    /// - Returns: The sender.
    static func sender(of message: MessageRow, ownAddresses: Set<String>) -> String {
        if let email = message.fromEmail?.lowercased(), ownAddresses.contains(email) {
            return "You"
        }
        return MessageFormatting.sender(of: message)
    }
}

/// The Figma "Thread message" row: padding 8/12/8/12, 2 apart, radius 8.
/// The sender (Body, text/primary, filling; Semibold when current) and the
/// date (Caption, text/tertiary), 6 apart; then the snippet (Callout,
/// text/secondary, one line). The current row: bg/selected with a 2 pt
/// accent bar on the left.
struct ThreadPanelRow: View {
    /// The sender.
    let sender: String
    /// The date.
    let date: String
    /// The snippet.
    let snippet: String
    /// Whether the tab shows this message.
    let isCurrent: Bool
    /// Shows it.
    let action: () -> Void

    /// The row as a plain button.
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(sender)
                        .font(isCurrent ? Typography.headline : Typography.body)
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 18)
                    Text(date)
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(Palette.textTertiary)
                        .frame(height: 14)
                }
                Text(snippet)
                    .font(Typography.callout)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 16)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .background(isCurrent ? Palette.selected : Color.clear)
            .overlay(alignment: .leading) {
                if isCurrent {
                    Rectangle().fill(Palette.accent).frame(width: 2)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(sender), \(snippet)")
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
    }
}
