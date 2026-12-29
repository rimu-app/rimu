import RimuCore
import SwiftUI

/// The Figma "From" row of an expanded message: a 32 pt avatar (coloured, or
/// the company logo, while sender avatars are on; else plain initials), the
/// sender (Headline) with the address (Caption), below them the date, "·" and
/// the recipients (Figma "67 · Date in the message header"), then the cc
/// line, and at the right the per-message actions (Figma "Message actions",
/// icon buttons 2 apart): the shield button "Remote content" first, for a message whose
/// sender is always loaded (Figma "42 · Quieter remote content note"; see
/// `RemoteContentButton`), then the contrast button "Show Original", where the body is
/// one that gets darkened (Figma 424:50101, pressed 424:50510), then for
/// HTML mail the reader button, "Simplify" while the mail is shown as sent
/// and "Show Original" in the Active state while it is simplified (Figma
/// 467:55296, 467:55356), then reply, then "More" with the message's menu
/// (`MoreMessageButton`).
///
/// After the address, on signed mail: the signature mark with its popover
/// (`SigningMark`, Figma "45 · Signed mail"). Then, for a message that offers it: "·" and the
/// "Unsubscribe" link with its confirmation popover, or "· Unsubscribe
/// requested" once a request went to that sender (`UnsubscribeLink`).
///
/// The buttons' titles stand on the date's line. Buttons without titles, and
/// the avatar, are centred on the sender's and the date's lines, so a cc line
/// below moves neither.
struct MessageFromRow: View {
    /// The main window model.
    let model: AppModel
    /// The reader showing the message (its popover state); `nil` shows no "Unsubscribe".
    var reader: ReaderModel?
    /// The message.
    let row: MessageRow
    /// Its header details, once loaded.
    let details: MessageDetailsInfo?
    /// Whether the message's original is shown instead of the darkened
    /// version; `nil` when the body is not one that gets darkened, so the
    /// "Show Original" button is not offered.
    var showsOriginal: Bool?
    /// Whether the message is shown simplified; `nil` when it cannot be
    /// simplified (plain text, or its body is not loaded), so the
    /// "Simplify" button is not offered.
    var isSimplified: Bool?
    /// The message's remote content note where it shows in this row (the
    /// sender is always loaded); `nil` otherwise, so the shield button is
    /// not offered.
    var remoteContent: RemoteContentNote?
    /// The tooltip of the row's parts that are not controls (the avatar and
    /// the date), saying what a click on the row does; empty for none. The
    /// controls keep their own tooltips, and the sender and the address have
    /// the person's details (`ContactDetailsPanel`), or this one without any.
    var rowTooltip: String = ""

    /// Whether the window shows titles under icons.
    @Environment(\.showsIconTitles) private var showsIconTitles: Bool

    /// Avatar, who and actions, 10 apart.
    var body: some View {
        HStack(alignment: .senderAndDate, spacing: 10) {
            avatar
                .rowTooltip(rowTooltip)
            HStack(alignment: showsIconTitles ? .dateBaseline : .senderAndDate, spacing: 10) {
                who
                Spacer(minLength: 8)
                actions
            }
        }
    }

    /// The sender's line, the date's line and the cc line.
    private var who: some View {
        VStack(alignment: .leading, spacing: 1) {
            VStack(alignment: .leading, spacing: 1) {
                senderLine
                dateLine
            }
            .alignmentGuide(.senderAndDate) { $0[VerticalAlignment.center] }
            if let details, !details.cc.isEmpty {
                PeopleLine(label: "cc", people: details.cc)
            }
        }
    }

    /// The sender and the address, then the marks and links the message has.
    private var senderLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            MatchedText(
                text: MessageFormatting.sender(of: row), place: MessageRowView.hasSender(row) ? .sender : nil,
                font: Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .contactDetails(of: sender, tooltip: rowTooltip)
            if let email = row.fromEmail, row.fromName?.isEmpty == false {
                Text(email)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .contactDetails(of: sender, tooltip: rowTooltip)
            }
            if let reader, let opened = details?.encryption.flatMap({ EncryptionNote(status: $0).details }) {
                EncryptionMark(
                    details: opened, isOpen: reader.encryptionPopover == row.id,
                    onToggle: { reader.toggleEncryption(for: row.id) },
                    onClose: { reader.closeEncryption() })
            }
            if let reader, let status = details?.signing {
                SigningMark(
                    note: SigningNote(status: status), isOpen: reader.signingPopover == row.id,
                    onToggle: { reader.toggleSigning(for: row.id) },
                    onClose: { reader.closeSigning() },
                    onAddKey: { address in
                        let id: UInt64 = row.id
                        Task { await model.addSenderKey(for: address, signing: id, in: reader, panels: .live) }
                    })
            }
            if let reader, let state = model.unsubscribe.state(for: row.id) {
                UnsubscribeLink(
                    state: state, isOpen: reader.unsubscribePopover == row.id,
                    phase: model.unsubscribe.popoverPhase(for: row.id, failed: reader.unsubscribeFailed),
                    onToggle: { reader.toggleUnsubscribe(for: row.id) },
                    onClose: { reader.closeUnsubscribe() },
                    onConfirm: {
                        let row: MessageRow = row
                        model.startUnsubscribing(from: row, in: reader)
                    })
            }
        }
        .lineLimit(1)
        .textSelection(.enabled)
    }

    /// Who sent the message, for the details on hover.
    private var sender: Person {
        Person(name: row.fromName, email: row.fromEmail ?? "")
    }

    /// The date, "·" and the recipients, 6 apart; without a date only the
    /// recipients. The date and "·" keep their width, so a long list of
    /// recipients gives way.
    private var dateLine: some View {
        let date: String = MessageFormatting.fullDate(row.date)
        let recipients: [Person] = details?.to ?? []
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            if !date.isEmpty {
                caption(date)
                if !recipients.isEmpty {
                    caption("·")
                        .accessibilityHidden(true)
                }
            }
            if !recipients.isEmpty {
                PeopleLine(label: "to", people: recipients)
            }
        }
        .alignmentGuide(.dateBaseline) { $0[.firstTextBaseline] }
    }

    /// A piece of the date's line that is never cut and shows the row's tooltip.
    ///
    /// - Parameter text: The text.
    /// - Returns: The view.
    private func caption(_ text: String) -> some View {
        Text(text)
            .font(Typography.caption)
            .tracking(Typography.captionTracking)
            .foregroundStyle(Palette.textTertiary)
            .fixedSize()
            .rowTooltip(rowTooltip)
    }

    /// The buttons for this message.
    private var actions: some View {
        HStack(spacing: 2) {
            if let reader, let remoteContent {
                RemoteContentButton(
                    note: remoteContent, isOpen: reader.remoteContentPopover == row.id,
                    onToggle: { reader.toggleRemoteContent(for: row.id) },
                    onClose: { reader.closeRemoteContent() },
                    onStop: {
                        let id: UInt64 = row.id
                        reader.closeRemoteContent()
                        Task { await model.remoteContent(.stop, messageID: id, in: reader) }
                    })
            }
            if let showsOriginal {
                IconButton(
                    icon: .contrast, title: BodyPaper.showOriginalTitle,
                    tooltip: BodyPaper.toggleTitle(showsOriginal: showsOriginal), caption: "Original",
                    isActive: showsOriginal
                ) {
                    model.originals.toggle(row.id)
                }
            }
            if let isSimplified {
                IconButton(
                    icon: .reader, title: SimplifiedChoices.simplifyTitle,
                    tooltip: SimplifiedChoices.toggleTitle(isSimplified: isSimplified),
                    caption: SimplifiedChoices.simplifyTitle, isActive: isSimplified
                ) {
                    model.simplified.toggle(row.id)
                }
            }
            ReplyToMessageButton(model: model, reader: reader, messageID: row.id)
            if let reader {
                MoreMessageButton(model: model, reader: reader, messageID: row.id)
            }
        }
    }

    /// The 32 pt avatar: the sender's colour or logo while sender avatars are
    /// on, else the plain initials of the shown name.
    @ViewBuilder
    private var avatar: some View {
        if model.appearance.showsSenderAvatars {
            let own: Bool = row.fromEmail.map { model.ownAddresses.contains($0) } ?? false
            SenderAvatar(
                sender: AvatarSender(name: row.fromName, email: row.fromEmail, isOwn: own, proof: SenderLogoStore.Proof(row)),
                size: Metrics.scaled(32), logos: model.logos)
        } else {
            SenderAvatar(
                sender: AvatarSender(name: row.fromName, email: row.fromEmail), size: Metrics.scaled(32),
                style: .plain(Self.initials(of: MessageFormatting.sender(of: row))))
        }
    }

    /// Up to two initials of a name ("Anna Petrova" gives "AP"), for the plain
    /// avatars (`AvatarInitials.plain`).
    ///
    /// - Parameter name: The sender's name or address.
    /// - Returns: The initials, uppercased.
    nonisolated static func initials(of name: String) -> String {
        AvatarInitials.plain(of: name)
    }
}

extension VerticalAlignment {
    /// The middle of the sender's and the date's lines together; a view that sets no guide has its own middle there.
    private enum SenderAndDate: AlignmentID {
        /// The view's middle.
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[VerticalAlignment.center]
        }
    }

    /// The baseline of the date's line; a view that sets no guide has its last text's baseline there.
    private enum DateBaseline: AlignmentID {
        /// The baseline of the view's last text.
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[.lastTextBaseline]
        }
    }

    /// Centres a view on the sender's and the date's lines.
    fileprivate static let senderAndDate: VerticalAlignment = VerticalAlignment(SenderAndDate.self)
    /// Puts a view's last text on the date's line.
    fileprivate static let dateBaseline: VerticalAlignment = VerticalAlignment(DateBaseline.self)
}
