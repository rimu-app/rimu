import SwiftUI

/// The floating bar after an action ("Archived · Undo") or with a short notice.
struct UndoBar: View {
    /// The main window model.
    let model: AppModel

    /// The undo offer if there is one, else the notice, else nothing.
    var body: some View {
        Group {
            if let offer = model.undo.offer {
                bar {
                    Text(offer.label)
                        .foregroundStyle(Palette.textPrimary)
                    Button("Undo") {
                        Task { await model.perform(.undo) }
                    }
                    .buttonStyle(.link)
                    .foregroundStyle(Palette.accent)
                    Text(MailCommand.undo.shortcutLabel)
                        .foregroundStyle(Palette.textTertiary)
                }
            } else if let notice = model.notice {
                bar {
                    Text(notice)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(2)
                    Button {
                        model.dismissNotice()
                    } label: {
                        IconView(.x, size: 12, color: Palette.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.textTertiary)
                    .help("Dismiss")
                }
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.undo.offer)
        .animation(.easeOut(duration: 0.15), value: model.notice)
    }

    /// The bar's shape around some content.
    ///
    /// - Parameter content: The bar's items.
    /// - Returns: The styled bar.
    private func bar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 10, content: content)
            .font(Typography.body)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Palette.surface, in: Capsule())
            .overlay(Capsule().stroke(Palette.borderSubtle, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            .padding(.bottom, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
