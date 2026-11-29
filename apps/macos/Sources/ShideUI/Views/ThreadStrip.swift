import SwiftUI

/// The Figma "Thread strip" (81:7857) under a mail tab's thread header, for a
/// message with a thread: 40 high, bg/window, radius 8, padding 6/6/6/12,
/// 8 apart; icon/reply-all (14), "Message 5 of 5 in a thread" (Callout,
/// text/secondary, filling) and a ghost button "Show thread" / "Hide thread"
/// with its ";" key.
struct ThreadStrip: View {
    /// The shown message's index in the thread (0 is the oldest).
    let index: Int
    /// Messages in the thread.
    let count: Int
    /// Whether the thread panel is open.
    let isPanelOpen: Bool
    /// Opens or closes the thread panel.
    let onToggle: () -> Void

    /// The strip.
    var body: some View {
        HStack(spacing: 8) {
            IconView(.replyAll, size: 14)
                .frame(width: 14, height: 14)
            Text(Self.positionText(index: index, count: count))
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 16)
            GhostButton(title: isPanelOpen ? "Hide thread" : "Show thread", key: ";", action: onToggle)
        }
        .padding(.top, 6)
        .padding(.trailing, 6)
        .padding(.bottom, 6)
        .padding(.leading, 12)
        .frame(height: 40)
        .background(Palette.window, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// "Message 5 of 5 in a thread".
    ///
    /// - Parameters:
    ///   - index: The shown message's index, 0 for the oldest.
    ///   - count: Messages in the thread.
    /// - Returns: The text.
    static func positionText(index: Int, count: Int) -> String {
        "Message \(index + 1) of \(count) in a thread"
    }
}

/// The Figma "Button" Kind=Ghost with a shortcut: no fill or border, padding
/// 5/12/5/12, radius 6; the label (Body Medium, text/secondary) and the key
/// (Caption, text/secondary), 8 apart. bg/hover under the pointer.
struct GhostButton: View {
    /// The label.
    let title: String
    /// The shortcut shown after the label.
    let key: String
    /// What the button does.
    let action: () -> Void

    /// Whether the pointer is over the button.
    @State private var hovering: Bool = false

    /// The button.
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textSecondary)
                    .frame(height: 18)
                Text(key)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textSecondary)
                    .frame(height: 14)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 12)
            .background(hovering ? Palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
    }
}
