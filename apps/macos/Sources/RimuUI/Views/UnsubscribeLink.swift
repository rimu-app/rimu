import RimuCore
import SwiftUI

/// "Unsubscribe" at the end of a message's sender line (Figma "31 ·
/// Unsubscribe"): "·" (Caption, text/tertiary) and the link (Caption
/// Medium, text/accent), or "· Unsubscribe requested" (Caption,
/// text/tertiary) once a request went to that sender. A click opens the
/// confirmation popover 4 below the link, left-aligned with it; nothing is
/// sent before its button is pressed.
struct UnsubscribeLink: View {
    /// What the line shows.
    let state: UnsubscribeModel.LinkState
    /// Whether the confirmation popover is open.
    let isOpen: Bool
    /// What the open popover shows.
    var phase: UnsubscribeModel.PopoverPhase = .confirm
    /// Opens or closes the popover.
    let onToggle: @MainActor () -> Void
    /// Closes the popover.
    let onClose: @MainActor () -> Void
    /// The popover's button was pressed.
    let onConfirm: @MainActor () -> Void

    /// The link's frame (global), where a click is not "outside" the popover.
    @State private var linkFrame: CGRect = .zero

    /// The separator and the link or the text.
    var body: some View {
        switch state {
        case .link(let offer):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                separator
                link(offer)
            }
        case .requested:
            Text("· \(UnsubscribeText.requested)")
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
        }
    }

    /// The "·" before the link.
    private var separator: some View {
        Text("·")
            .font(Typography.caption)
            .tracking(Typography.captionTracking)
            .foregroundStyle(Palette.textTertiary)
    }

    /// The link and, while open, its popover.
    ///
    /// - Parameter offer: What the message offers.
    /// - Returns: The link.
    private func link(_ offer: UnsubscribeOffer) -> some View {
        Button(action: onToggle) {
            Text(UnsubscribeText.link)
                .font(Typography.captionMedium)
                .foregroundStyle(Palette.textAccent)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .menuOpenerAccessibility(isOpen: isOpen)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { linkFrame = $0 }
        .overlay(alignment: .topLeading) {
            if isOpen {
                UnsubscribePopover(offer: offer, phase: phase, anchor: linkFrame, onClose: onClose, onConfirm: onConfirm)
                    .fixedSize()
                    .offset(y: linkFrame.height + 4)
            }
        }
        .accessibilityLabel(UnsubscribeText.link)
    }
}

/// The confirmation popover (Figma 489:58964): the note popover card with
/// the heading "UNSUBSCRIBE", one wrapping sentence saying what will happen
/// (Body, text/primary, 13/18; padding 2/10/8/10) and one button
/// ("Unsubscribe", "Send Email" or "Open Page"; padding 4/10/8/10). While a
/// one-click request runs the button reads "Unsubscribing…" and is greyed
/// out; after one that failed the sentence says so in status/danger and the
/// button reads "Try Again" ("After pressing" on the variants board). For
/// a sender the mail provider did not confirm, a warning stands between the
/// sentence and the button in every phase (`UnsubscribeSenderWarning`). Esc
/// or a click outside it (and outside the link) closes it.
struct UnsubscribePopover: View {
    /// What the message offers.
    let offer: UnsubscribeOffer
    /// What the popover shows.
    var phase: UnsubscribeModel.PopoverPhase = .confirm
    /// The link's frame (global), where a click is not "outside".
    let anchor: CGRect
    /// Closes the popover.
    let onClose: @MainActor () -> Void
    /// The button was pressed.
    let onConfirm: @MainActor () -> Void

    /// The sentence: what will happen, or that the request failed.
    private var sentence: String {
        switch (phase, offer.method) {
        case (.failed, .oneClick(let host)):
            return UnsubscribeText.failed(host: host)
        case (.confirm, _), (.sending, _), (.failed, .email), (.failed, .webPage):
            return UnsubscribeText.sentence(for: offer)
        }
    }

    /// Whether the sentence reports a failure (status/danger).
    private var sentenceIsFailure: Bool {
        switch (phase, offer.method) {
        case (.failed, .oneClick):
            return true
        case (.confirm, _), (.sending, _), (.failed, .email), (.failed, .webPage):
            return false
        }
    }

    /// The button's title for the phase.
    private var buttonTitle: String {
        switch phase {
        case .confirm:
            return UnsubscribeText.button(for: offer)
        case .sending:
            return UnsubscribeText.sending
        case .failed:
            return sentenceIsFailure ? UnsubscribeText.tryAgain : UnsubscribeText.button(for: offer)
        }
    }

    /// The popover card.
    var body: some View {
        NotePopoverCard(anchor: anchor, label: UnsubscribeText.heading, onClose: onClose) {
            NotePopoverHeading(title: UnsubscribeText.heading)
            // Body is 13/18 in the design: 2 between lines and 1 above and below the 16 pt line.
            Text(sentence)
                .font(Typography.body)
                .foregroundStyle(sentenceIsFailure ? Palette.danger : Palette.textPrimary)
                .lineSpacing(2)
                // The sender line it hangs from is one line; the sentence wraps.
                .lineLimit(nil)
                .padding(.vertical, 1)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
                .padding(.trailing, 10)
                .padding(.bottom, 8)
                .padding(.leading, 10)
            if let warning = UnsubscribeText.senderWarning(for: offer) {
                UnsubscribeSenderWarning(text: warning)
            }
            PopoverButton(title: buttonTitle, isBusy: phase == .sending, action: onConfirm)
                .padding(.top, 4)
                .padding(.trailing, 10)
                .padding(.bottom, 8)
                .padding(.leading, 10)
        }
    }
}

/// The popover's warning for a sender the mail provider did not confirm
/// (Figma "49 · Unsubscribe, unconfirmed sender", "Sender note"): icon/alert
/// (14) in status/warning, level with the first line, 6 from the wrapping
/// text (Body, text/secondary, 13/18); padding 0/10/8/10. VoiceOver reads
/// the text as one element of the popover; the icon says nothing.
struct UnsubscribeSenderWarning: View {
    /// The warning (`UnsubscribeText.senderWarning`).
    let text: String

    /// The icon and the text.
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            // The icon sits 2 below the top of the 18 pt first line.
            IconView(.alert, size: Metrics.scaled(14), color: Palette.warning)
                .padding(.top, 2)
            // Body is 13/18 in the design: 2 between lines and 1 above and below the 16 pt line.
            Text(text)
                .font(Typography.body)
                .foregroundStyle(Palette.textSecondary)
                .lineSpacing(2)
                .lineLimit(nil)
                .padding(.vertical, 1)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.trailing, 10)
        .padding(.bottom, 8)
        .padding(.leading, 10)
        .accessibilityElement(children: .combine)
    }
}
