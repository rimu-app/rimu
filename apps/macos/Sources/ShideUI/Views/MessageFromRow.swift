import ShideCore
import SwiftUI

/// The Figma "From" row of an expanded message: a 32 pt initials avatar, the
/// sender (Headline) with the address (Caption), the recipients below, the
/// date, and the per-message actions (reply).
struct MessageFromRow: View {
    /// The main window model.
    let model: AppModel
    /// The message.
    let row: MessageRow
    /// Its header details, once loaded.
    let details: MessageDetailsInfo?

    /// Avatar, who, date and actions, 10 apart.
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(Self.initials(of: MessageFormatting.sender(of: row)))
                .font(Typography.captionMedium)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textSecondary)
                .frame(width: 32, height: 32)
                .background(Palette.inset, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(MessageFormatting.sender(of: row))
                        .font(Typography.headline)
                        .foregroundStyle(Palette.textPrimary)
                    if let email = row.fromEmail, row.fromName?.isEmpty == false {
                        Text(email)
                            .font(Typography.caption)
                            .tracking(Typography.captionTracking)
                            .foregroundStyle(Palette.textTertiary)
                    }
                }
                .lineLimit(1)
                .textSelection(.enabled)
                if let details {
                    if !details.to.isEmpty {
                        PeopleLine(label: "to", people: details.to)
                    }
                    if !details.cc.isEmpty {
                        PeopleLine(label: "cc", people: details.cc)
                    }
                }
            }
            Spacer(minLength: 8)
            Text(MessageFormatting.fullDate(row.date))
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
            IconButton(icon: .reply, title: "Reply", tooltip: "Reply to this message") {
                let id: UInt64 = row.id
                Task { await model.openQuickReply(.reply, to: id) }
            }
        }
    }

    /// Up to two initials of a name ("Anna Petrova" gives "AP").
    ///
    /// - Parameter name: The sender's name or address.
    /// - Returns: The initials, uppercased.
    nonisolated static func initials(of name: String) -> String {
        let words: [Substring] = name.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "@" })
        let letters: [Character] = words.prefix(2).compactMap(\.first)
        return letters.isEmpty ? "?" : String(letters).uppercased()
    }
}
