import AppKit
import RimuCore
import SwiftUI

/// What the attachment chips can do, bound to one message.
@MainActor
struct AttachmentActions {
    /// The main window model.
    let model: AppModel
    /// Where the attachments come from.
    let source: AttachmentSource

    /// Actions on a stored message's attachments.
    ///
    /// - Parameters:
    ///   - model: The main window model.
    ///   - messageID: The message.
    init(model: AppModel, messageID: UInt64) {
        self.model = model
        self.source = .message(messageID)
    }

    /// Actions on attachments from a source (a message or the Outbox).
    ///
    /// - Parameters:
    ///   - model: The main window model.
    ///   - source: Where they come from.
    init(model: AppModel, source: AttachmentSource) {
        self.model = model
        self.source = source
    }

    /// Show an attachment in Quick Look.
    ///
    /// - Parameter index: The attachment's position.
    func preview(_ index: Int) {
        Task { await model.perform(.preview, from: source, index: index) }
    }

    /// Open an attachment with its default app.
    ///
    /// - Parameter index: The attachment's position.
    func open(_ index: Int) {
        Task { await model.perform(.open, from: source, index: index) }
    }

    /// Ask where to save an attachment, then save it there.
    ///
    /// - Parameters:
    ///   - index: The attachment's position.
    ///   - name: The suggested file name (sanitised).
    func saveAs(_ index: Int, name: String) {
        let panel: NSSavePanel = NSSavePanel()
        panel.nameFieldStringValue = AttachmentSession.sanitizedName(name)
        panel.canCreateDirectories = true
        let model: AppModel = self.model
        let source: AttachmentSource = self.source
        panel.begin { response in
            guard response == .OK, let url = panel.url else {
                return
            }
            Task { @MainActor in
                await model.saveAttachment(from: source, index: index, to: url)
            }
        }
    }

    /// Ask for a folder, then save every attachment into it ("Save All…").
    ///
    /// - Parameter attachments: The message's attachments, in order.
    func saveAll(_ attachments: [AttachmentInfo]) {
        Task { await model.saveAllAttachments(from: source, attachments: attachments) }
    }
}

/// The Figma "Attachments" row: chips 8 apart, each radius 8 on bg/surface
/// with a border/subtle outline, padding 8/12/8/10, a 28 pt type slot (bg/inset,
/// radius 6) with a 16 pt icon, the name (Body Medium) and "PDF · 184 KB" (Caption).
///
/// Clicking a chip shows it in Quick Look; the context menu offers Open and
/// Save As…. Types that can run code offer only Save As, and say why.
/// Two or more attachments are followed by the "Save All…" link (Figma
/// "38 · Save all attachments": Body Medium in text/accent, padding 6/8,
/// centred on the chips), which is also the last line of each chip's menu.
/// While the chips and the link fit the width they sit in one row; when
/// they do not, only the chips scroll and the link stays at the row's end,
/// so it can always be reached.
/// Dragging a chip out copies the file to Finder or another app
/// (`AttachmentDragSource`); the button under the layer serves the keyboard
/// and accessibility.
struct AttachmentsRow: View {
    /// The attachments.
    let attachments: [AttachmentInfo]
    /// What the chips do; `nil` shows them without actions.
    let actions: AttachmentActions?

    /// Whether the row has the "Save All…" link and menu line: with actions
    /// and two or more attachments.
    private var offersSaveAll: Bool {
        actions != nil && AppModel.offersSaveAll(count: attachments.count)
    }

    /// The chips in one row, the link after them; when that is wider than
    /// the row, the chips scroll and the link stays beside them.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                chips
                saveAllLink
            }
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    chips
                }
                saveAllLink
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The chips, 8 apart.
    private var chips: some View {
        HStack(spacing: 8) {
            ForEach(Array(attachments.enumerated()), id: \.offset) { index, attachment in
                chip(attachment, index: index)
            }
        }
    }

    /// The "Save All…" link, when the row offers it.
    @ViewBuilder private var saveAllLink: some View {
        if offersSaveAll, let actions {
            Button {
                actions.saveAll(attachments)
            } label: {
                Text(SaveAllText.link)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textAccent)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(18))
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel(SaveAllText.linkLabel)
        }
    }

    /// One attachment chip with its click and menu actions.
    ///
    /// - Parameters:
    ///   - attachment: The attachment.
    ///   - index: Its position.
    /// - Returns: The chip.
    @ViewBuilder
    private func chip(_ attachment: AttachmentInfo, index: Int) -> some View {
        let name: String = attachment.filename.isEmpty ? "Untitled" : attachment.filename
        let saveOnly: Bool = RiskyFileTypes.isRisky(filename: attachment.filename, mime: attachment.mime)
        let label: AttachmentChip = AttachmentChip(attachment: attachment, saveOnly: saveOnly)
        if let actions {
            Button {
                if saveOnly {
                    actions.saveAs(index, name: name)
                } else {
                    actions.preview(index)
                }
            } label: {
                label
            }
            .buttonStyle(.plain)
            .overlay {
                AttachmentDragSource(
                    model: actions.model,
                    item: AttachmentDragItem(source: actions.source, index: index, filename: attachment.filename, mime: attachment.mime)
                ) {
                    if saveOnly {
                        actions.saveAs(index, name: name)
                    } else {
                        actions.preview(index)
                    }
                }
            }
            .contextMenu {
                if !saveOnly {
                    Button("Quick Look") { actions.preview(index) }
                    Button("Open") { actions.open(index) }
                }
                Button("Save As…") { actions.saveAs(index, name: name) }
                if offersSaveAll {
                    Button(SaveAllText.link) { actions.saveAll(attachments) }
                }
            }
            .help(saveOnly ? "\(name): \(RiskyFileTypes.explanation)" : "\(name): click for Quick Look; drag to copy; right-click to open or save")
            .accessibilityLabel(saveOnly ? "\(name), save only" : name)
        } else {
            label
        }
    }
}

/// The look of one attachment chip.
struct AttachmentChip: View {
    /// The attachment.
    let attachment: AttachmentInfo
    /// Whether it can only be saved (marked with the alert icon).
    let saveOnly: Bool

    /// Type slot, name and meta line.
    var body: some View {
        HStack(spacing: 10) {
            IconView(saveOnly ? .alert : AttachmentFormatting.icon(forMIME: attachment.mime), color: saveOnly ? Palette.warning : Palette.textSecondary)
                .padding(6)
                .background(Palette.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 0) {
                MatchedText(
                    text: attachment.filename.isEmpty ? "Untitled" : attachment.filename,
                    place: attachment.filename.isEmpty ? nil : .attachmentName, font: Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(18))
                Text(AttachmentFormatting.meta(mime: attachment.mime, filename: attachment.filename, size: attachment.size))
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: Metrics.scaled(14))
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 8)
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .contentShape(Rectangle())
    }
}
