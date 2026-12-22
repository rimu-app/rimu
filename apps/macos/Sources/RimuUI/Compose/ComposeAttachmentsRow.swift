import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Figma compose "Attachments" row: a top hairline, padding 10/20, chips
/// 8 apart (the reading-pane chip look) with a remove button. Inline images
/// say "shown in the text"; once their reference is gone they say "attached".
/// Images shown by the quoted original have no chip (`listedAttachments`).
struct ComposeAttachmentsRow: View {
    /// The draft.
    let model: ComposeModel

    /// The chips.
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.draft.listedAttachments) { attachment in
                    ComposeAttachmentChip(model: model, attachment: attachment)
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 20)
        }
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
    }
}

/// One attachment of a draft as the Figma "Attachment" (padding 8/12/8/10,
/// 10 apart: a 28 pt type tile, name and meta) with a remove button. Inline
/// images say "shown in the text"; once their reference is gone they say
/// "attached". An image shown in the text has the image size pop-up before
/// the remove button (Figma "Attachment, inline image" in section 44); its
/// menu asks the editor to write the chosen width, and has the "Reduce
/// file size" line. An attached image that the text does not show has the
/// file size pop-up there instead ("Attachment, image" in section 47):
/// "Original" or "Reduced". An image sent reduced says so in its meta:
/// "PNG · 420 KB, was 1.8 MB". Used by the compose window and the quick reply.
struct ComposeAttachmentChip: View {
    /// The draft.
    let model: ComposeModel
    /// The attachment.
    let attachment: ComposeAttachment
    /// Removes it; `nil` removes it from the draft directly.
    var onRemove: (@MainActor () -> Void)?

    /// The chip.
    var body: some View {
        let inline: Bool = attachment.isShownInline(in: model.draft.markdown)
        let reduction: ImageReductionChoice? = model.imageReductionChoice(for: attachment)
        HStack(spacing: 10) {
            IconView(attachment.mime.lowercased().hasPrefix("image/") ? .image : .draft)
                .padding(6)
                .background(Palette.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 0) {
                Text(attachment.filename)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(18))
                Text(ImageReductionText.chipMeta(of: attachment, reduction: reduction, inline: inline))
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: Metrics.scaled(14))
            }
            if inline, let cid = attachment.inlineCid, let original = model.inlineImagePixelWidth(cid: cid) {
                ImageSizePopUp(
                    opener: "chip-\(attachment.id.uuidString)", current: model.inlineImageWidth(cid: cid), original: original,
                    reduction: reduction,
                    onChoose: { width in
                        model.requestInlineImageWidth(width, cid: cid)
                    },
                    onToggleReduction: {
                        model.toggleReducesFileSize(cid: cid)
                    })
            } else if !inline, let reduction {
                ImageFileSizePopUp(opener: "file-size-\(attachment.id.uuidString)", reduction: reduction) { reduced in
                    model.setReducesFileSize(reduced, attachment: attachment.id)
                }
            }
            IconButton(icon: .x, title: "Remove \(attachment.filename)") {
                if let onRemove {
                    onRemove()
                } else {
                    model.removeAttachment(attachment.id)
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
    }
}

/// Open panels for compose.
@MainActor
enum ComposePanels {
    /// Let the user choose files.
    ///
    /// - Parameters:
    ///   - imagesOnly: Whether only images can be chosen.
    ///   - completion: Receives the chosen files (not called on cancel).
    static func chooseFiles(imagesOnly: Bool, completion: @escaping @MainActor ([URL]) -> Void) {
        let panel: NSOpenPanel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if imagesOnly {
            panel.allowedContentTypes = [.image]
        }
        panel.begin { response in
            guard response == .OK else {
                return
            }
            let urls: [URL] = panel.urls
            MainActor.assumeIsolated { completion(urls) }
        }
    }
}

/// Reading file URLs from a drop.
@MainActor
enum ComposeDrop {
    /// Attach dropped items to a draft. They count as being added from
    /// here on, so a Send pressed while they name their files waits.
    ///
    /// - Parameters:
    ///   - providers: The dropped items.
    ///   - model: The draft.
    /// - Returns: `false` when the draft takes no edits now (it is with the
    ///   core to be queued, or was sent): the drop is refused.
    static func attach(_ providers: [NSItemProvider], to model: ComposeModel) -> Bool {
        guard model.acceptsEdits else {
            return false
        }
        model.beginAddition()
        load(providers) { urls, failure in
            Task {
                defer { model.endAddition() }
                if !urls.isEmpty {
                    await model.attach(urls: urls)
                }
                if let failure {
                    model.additionFailed("Could not read the file: \(failure)")
                }
            }
        }
        return true
    }

    /// Load the file URLs of dropped items, then hand them over together.
    ///
    /// - Parameters:
    ///   - providers: The dropped items.
    ///   - completion: Receives the file URLs (only regular files; none
    ///     when there are none) and why an item gave no URL, if one did not.
    private static func load(
        _ providers: [NSItemProvider], completion: @escaping @MainActor (_ urls: [URL], _ failure: String?) -> Void
    ) {
        let collected: LockedURLs = LockedURLs()
        let group: DispatchGroup = DispatchGroup()
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, error in
                if let url {
                    if url.isFileURL, !url.hasDirectoryPath {
                        collected.append(url)
                    }
                } else {
                    collected.fail((error ?? CocoaError(.fileReadUnknown)).localizedDescription)
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated { completion(collected.all, collected.failure) }
        }
    }

    /// URLs collected from several callbacks.
    final class LockedURLs: @unchecked Sendable {
        /// Guards `urls`.
        private let lock: NSLock = NSLock()
        /// The URLs.
        private var urls: [URL] = []
        /// Why an item gave no URL.
        private var problem: String?

        /// An item gave no URL.
        ///
        /// - Parameter reason: Why.
        func fail(_ reason: String) {
            lock.withLock { problem = reason }
        }

        /// Why an item gave no URL, if one did not.
        var failure: String? {
            lock.withLock { problem }
        }

        /// Add one.
        ///
        /// - Parameter url: The URL.
        func append(_ url: URL) {
            lock.lock()
            urls.append(url)
            lock.unlock()
        }

        /// All collected, in arrival order.
        var all: [URL] {
            lock.lock()
            defer { lock.unlock() }
            return urls
        }
    }
}
