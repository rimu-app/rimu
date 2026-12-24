import SwiftUI

/// The Figma "Remote content note" (78:196) inside an expanded message,
/// between the From row and the body: 40 high, bg/window, radius 8, padding
/// 6/6/6/12, 4 apart, centred. A 14 pt shield, a 4 pt gap, the summary (Callout,
/// text/secondary), the trackers link when vendors are known (Callout,
/// text/accent; Figma 201:24071) with its popover 4 below it, flexible
/// space, then the links as ghost buttons; for a sender that is not
/// verified, or a message in Junk, the (i) button in the place of "Always
/// for this sender", its popover 4 below it, right-aligned with it. A
/// message from an always-loaded sender has no such line: its sender row
/// has the shield button instead (`RemoteContentButton`).
///
/// For a message that also has a translation note, that note's part
/// follows the links on the same line (Figma "Message notes, one line",
/// 462:54648; see `TranslationSegment`), and a line too narrow for the
/// trackers link's vendor names shows the count alone ("3 trackers"); one
/// still too narrow drops the translation part's summary and keeps its
/// link.
struct RemoteContentBar: View {
    /// What the note says and offers.
    let note: RemoteContentNote
    /// Whether the trackers popover is open.
    var showsTrackers: Bool = false
    /// Opens or closes the trackers popover (a click on the trackers link).
    var onTrackers: () -> Void = {}
    /// Closes the trackers popover (Esc, a click away).
    var onCloseTrackers: @MainActor () -> Void = {}
    /// Whether the (i) popover is open.
    var showsWhy: Bool = false
    /// Opens or closes the (i) popover (a click on the (i) button).
    var onWhy: () -> Void = {}
    /// Closes the (i) popover (Esc, a click away).
    var onCloseWhy: @MainActor () -> Void = {}
    /// The message's translation note, shown on the same line; `nil` for
    /// a message without one.
    var translation: TranslationNote? = nil
    /// Whether the translation menu is open.
    var showsTranslationMenu: Bool = false
    /// Opens or closes the translation menu (a click on the chevron).
    var onTranslationMenu: () -> Void = {}
    /// Closes the translation menu (Esc, a click away, a chosen row).
    var onCloseTranslationMenu: @MainActor () -> Void = {}
    /// Called with the translation link or menu row the user chose.
    var onTranslation: (TranslationAction) -> Void = { _ in }
    /// Called with the link the user chose.
    let onAction: (RemoteContentAction) -> Void

    /// The trackers link's frame (global), for the popover's outside clicks.
    @State private var linkFrame: CGRect = .zero
    /// The (i) button's frame (global), for the popover's outside clicks.
    @State private var whyFrame: CGRect = .zero

    /// The note: with a translation part, the widest of three lines that
    /// fits: everything, then the trackers count without the vendor names,
    /// then that without the translation part's summary (which shortens
    /// like the plain note when even it is too wide).
    var body: some View {
        Group {
            if translation != nil {
                ViewThatFits(in: .horizontal) {
                    line(trackers: note.trackersLink, translationSummary: true)
                    line(trackers: note.trackersCountLink, translationSummary: true)
                    line(trackers: note.trackersCountLink, translationSummary: false)
                }
            } else {
                line(trackers: note.trackersLink, translationSummary: true)
            }
        }
        .padding(.top, 6)
        .padding(.trailing, 6)
        .padding(.bottom, 6)
        .padding(.leading, 12)
        .frame(height: Metrics.scaled(40))
        .background(Palette.window, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// The note's line.
    ///
    /// - Parameters:
    ///   - trackers: The trackers link's text, or `nil` for none.
    ///   - translationSummary: Whether the translation part shows its summary.
    /// - Returns: The icon, summary, trackers link, links and translation part.
    private func line(trackers: String?, translationSummary: Bool) -> some View {
        HStack(spacing: 4) {
            IconView(note.icon, size: Metrics.scaled(14), color: Palette.textSecondary)
                .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
            Color.clear.frame(width: 4, height: 1)
            Text(note.summary)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(height: Metrics.scaled(16))
                // Whole before the trackers link and the flexible space take room; in a
                // note too narrow for both, the link's names shorten first.
                .layoutPriority(2)
            if let trackers {
                trackersLink(trackers)
            }
            Spacer(minLength: 0)
            ForEach(note.items, id: \.self) { item in
                switch item {
                case .link(let action):
                    RemoteContentLink(title: action.title) { onAction(action) }
                case .why:
                    whyButton
                }
            }
            if let translation {
                TranslationSegment(
                    note: translation, showsSummary: translationSummary, showsMenu: showsTranslationMenu,
                    onMenu: onTranslationMenu,
                    onCloseMenu: onCloseTranslationMenu, onAction: onTranslation)
            }
        }
    }

    /// The (i) button and, while open, its popover 4 below it, right-aligned
    /// with it so it stays inside the pane.
    private var whyButton: some View {
        RemoteContentWhyButton(action: onWhy)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { whyFrame = $0 }
            .overlay(alignment: .topTrailing) {
                if showsWhy, let why = note.why {
                    RemoteContentWhyPopover(why: why, anchor: whyFrame, onClose: onCloseWhy)
                        .fixedSize()
                        .offset(y: whyFrame.height + 4)
                }
            }
    }

    /// The trackers link (Callout, text/accent) and, while open, its popover
    /// 4 below it, left-aligned with it.
    ///
    /// - Parameter title: The link's text ("3 trackers: Mailchimp, HubSpot +1").
    /// - Returns: The link.
    private func trackersLink(_ title: String) -> some View {
        Button(action: onTrackers) {
            Text(title)
                .font(Typography.callout)
                .foregroundStyle(Palette.textAccent)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: Metrics.scaled(16))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { linkFrame = $0 }
        .overlay(alignment: .topLeading) {
            if showsTrackers {
                TrackersPopover(rows: TrackerRow.rows(of: note.blockedTrackers), anchor: linkFrame, onClose: onCloseTrackers)
                    .fixedSize()
                    .offset(y: linkFrame.height + 4)
            }
        }
        .accessibilityLabel(title)
        .layoutPriority(1)
    }
}

/// A link of the note: Figma Button Kind=Ghost, no fill or border, padding
/// 5/8/5/8, radius 6, 28 high, the label in Body Medium text/accent, not underlined.
struct RemoteContentLink: View {
    /// The label.
    let title: String
    /// The space before the label.
    var leading: CGFloat = 8
    /// The space after the label.
    var trailing: CGFloat = 8
    /// What the link does.
    let action: () -> Void

    /// Whether the pointer is over the link.
    @State private var hovering: Bool = false

    /// The link.
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Typography.bodyMedium)
                .foregroundStyle(Palette.textAccent)
                .lineLimit(1)
                .fixedSize()
                .frame(height: Metrics.scaled(18))
                .padding(.vertical, 5)
                .padding(.leading, leading)
                .padding(.trailing, trailing)
                .frame(height: Metrics.scaled(28))
                .background(hovering ? Palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
    }
}
