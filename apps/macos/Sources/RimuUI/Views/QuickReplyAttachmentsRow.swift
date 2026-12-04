import SwiftUI

/// The quick reply's attachments (Figma 173:22526), between the body and the
/// Actions row: padding 0/14/8/14, the compose window's Attachment chips
/// (with remove) 8 apart, wrapping onto further lines 8 apart. Images shown
/// by a forward's quoted original have no chip (`listedAttachments`).
struct QuickReplyAttachmentsRow: View {
    /// The quick reply.
    let quick: QuickReplyModel

    /// The chips.
    var body: some View {
        WrapLayout(spacing: 8, lineSpacing: 8) {
            ForEach(quick.compose.draft.listedAttachments) { attachment in
                ComposeAttachmentChip(model: quick.compose, attachment: attachment) {
                    quick.removeAttachment(attachment.id)
                }
                .fixedSize()
            }
        }
        .padding(.top, 0)
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
