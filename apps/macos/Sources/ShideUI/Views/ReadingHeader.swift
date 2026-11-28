import ShideCore
import SwiftUI

/// The reading pane header: subject, sender, date and actions.
struct ReadingHeader: View {
    /// The main window model.
    let model: AppModel
    /// The open message.
    let row: MessageRow

    /// Subject with actions on the right, then the sender line.
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(MessageFormatting.subject(of: row))
                    .font(Typography.title)
                    .foregroundStyle(Palette.textPrimary)
                    .textSelection(.enabled)
                    .lineLimit(3)
                Spacer(minLength: 8)
                MessageActionsBar(model: model, row: row)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(MessageFormatting.sender(of: row))
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                if let email = row.fromEmail, row.fromName?.isEmpty == false {
                    Text(email)
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textTertiary)
                }
                Spacer(minLength: 8)
                Text(MessageFormatting.fullDate(row.date))
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
            }
            .textSelection(.enabled)
        }
    }
}
