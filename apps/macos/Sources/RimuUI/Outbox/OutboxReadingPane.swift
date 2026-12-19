import RimuCore
import SwiftUI

/// The reading pane for a selected Outbox message (Figma 149:14985): the
/// normal pane padding (24 top, 40 at the sides), 14 apart: the subject
/// (Title), the "Send status" strip, the meta line (Caption, text/tertiary),
/// the message as it will be sent (its sanitised document) and its
/// attachments. A forward with an HTML original (Figma "Outbox, forward with
/// HTML original — Dark", 173:22655) shows the user's own text on the pane
/// and the original under it with its caption (`ForwardedOriginalCard`), on
/// the paper card when `OutgoingBody` says so;
/// an empty own text takes no space. No reply buttons. "No message
/// selected" without a selection.
struct OutboxReadingPane: View {
    /// The main window model.
    let model: AppModel
    /// The selected message as it will be sent, once read.
    @State private var message: OutgoingMessage?
    /// Which message `message` belongs to.
    @State private var loadedID: Int64?
    /// The appearance the pane is drawn in (decides the paper card).
    @Environment(\.colorScheme) private var colorScheme: ColorScheme

    /// The pane.
    var body: some View {
        Group {
            if let entry = model.outbox.selected {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(entry.subject.isEmpty ? "(no subject)" : entry.subject)
                            .font(Typography.title)
                            .tracking(Typography.titleTracking)
                            .foregroundStyle(Palette.textPrimary)
                            .frame(minHeight: Metrics.scaled(22))
                        SendStatusStrip(state: OutboxPresentation.strip(model.outboxPhase(entry))) { link in
                            perform(link, on: entry.id)
                        }
                        Text(meta(entry))
                            .font(Typography.caption)
                            .tracking(Typography.captionTracking)
                            .foregroundStyle(Palette.textTertiary)
                            .lineLimit(1)
                            .frame(height: Metrics.scaled(14))
                        if let message, loadedID == entry.id {
                            let parts: OutgoingBody = OutgoingBody(
                                message: message,
                                activeSet: ActiveTheme.shared.theme.set(for: colorScheme == .dark ? .dark : .light),
                                darkening: BodyPaper.darkening(setting: model.appearance.darkensLightEmails))
                            if let note = parts.note {
                                FittedMessageBody(
                                    document: note, messageID: Self.bodyKey(entry.id),
                                    loader: model.outgoingImageLoader(entry.id))
                            }
                            if let quoted = parts.quoted {
                                ForwardedOriginalCard(
                                    caption: parts.caption, style: ForwardedOriginalStyle.outbox(onPaper: parts.quotedOnPaper)
                                ) {
                                    FittedMessageBody(
                                        document: quoted, messageID: Self.bodyKey(entry.id),
                                        loader: model.outgoingImageLoader(entry.id), treatment: parts.quotedTreatment,
                                        drawsCard: false
                                    )
                                    // Another treatment (paper, darkened) starts a fresh layout.
                                    .id(
                                        BodyHeightCache.Key(
                                            messageID: Self.bodyKey(entry.id), document: quoted,
                                            treatment: parts.quotedTreatment))
                                }
                            }
                            if !message.attachments.isEmpty {
                                AttachmentsRow(
                                    attachments: message.attachments,
                                    actions: AttachmentActions(model: model, source: .outgoing(entry.id)))
                            }
                        }
                    }
                    .padding(.top, 24)
                    .padding(.horizontal, 40)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .task(id: entry.id) {
                    message = await model.outgoingMessage(entry.id)
                    loadedID = entry.id
                }
            } else {
                Text("No message selected")
                    .font(Typography.body)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.surface)
    }

    /// "To <recipients> · from <account> · tried N times · last try HH:MM".
    ///
    /// - Parameter entry: The entry.
    /// - Returns: The line.
    private func meta(_ entry: OutboxEntry) -> String {
        let summary: OutgoingSummary? = model.outbox.summaries[entry.id]
        let recipients: String =
            summary.map { OutboxPresentation.recipientList(people: $0.people, bcc: $0.bcc) }
            ?? entry.recipients.joined(separator: ", ")
        let account: String = model.accountName(entry.accountId) ?? ""
        // A message that could not be signed was never tried (Figma 626:88311).
        let unsigned: Bool = entry.error.flatMap(OutboxPresentation.couldNotSignReason) != nil
        return OutboxPresentation.metaLine(
            recipients: recipients, account: account, attempts: unsigned ? 0 : entry.attempts,
            lastAttempt: entry.lastAttempt)
    }

    /// Carry out a strip link.
    ///
    /// - Parameters:
    ///   - link: The link.
    ///   - id: The outbox id.
    private func perform(_ link: SendStatusLink, on id: Int64) {
        switch link {
        case .retry:
            Task { await model.retryOutgoing(id) }
        case .sendNow:
            Task { await model.sendOutgoingNow(id) }
        case .edit:
            Task { await model.editOutgoing(id) }
        case .cancel:
            Task { await model.cancelOutgoing(id) }
        }
    }

    /// A key for the body's measured height that no stored message uses.
    ///
    /// - Parameter outboxID: The outbox id.
    /// - Returns: The key.
    static func bodyKey(_ outboxID: Int64) -> UInt64 {
        UInt64.max - UInt64(clamping: outboxID)
    }
}
