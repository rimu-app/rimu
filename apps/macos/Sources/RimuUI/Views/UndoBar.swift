import SwiftUI

/// The floating bar after an action, as the Figma "Undo toast" (5:88):
/// padding 8/10/8/14, 12 apart, radius 10, bg/elevated, a 1 pt
/// border/subtle, the Popover shadow; the icon its offer has (see
/// `UndoToastStyle`), the message (Body), "Undo" (Body Medium, text/accent)
/// and the "z" keycap; after "Save All…" the action is "Show in Finder",
/// with no keycap. A failed action shows the "Error toast" instead
/// (in the window the action was taken in). Both sit bottom centre, 28 from the bottom edge. A short
/// notice uses the older bar.
struct UndoBar: View {
    /// Which window shows the bar.
    enum Place {
        /// The main window: offers taken there, and notices.
        case mainWindow
        /// The Settings window: offers taken there (a removed sender rule or
        /// mail rule) and a rule that could not be saved.
        case settings
    }

    /// The main window model.
    let model: AppModel
    /// Which window shows the bar.
    var place: Place = .mainWindow
    /// Whether the system asks for less motion.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion: Bool

    /// The undo offer if there is one for this window, else the notice (main window only).
    var body: some View {
        Group {
            if let failure = model.errorToast, errorBelongsHere(failure) {
                errorToast(failure)
            } else if let offer = model.undo.offer, belongsHere(offer) {
                toast(offer)
            } else if place == .mainWindow, let notice = model.notice {
                bar {
                    Text(notice)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(2)
                    Button {
                        model.dismissNotice()
                    } label: {
                        IconView(.x, size: Metrics.scaled(12), color: Palette.textTertiary)
                            // A 24 pt target; the layout frame stays 12 pt.
                            .contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.textTertiary)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
                }
            }
        }
        .animation(Motion.animation(.easeOut(duration: 0.15), reduce: reduceMotion), value: model.undo.offer)
        .animation(Motion.animation(.easeOut(duration: 0.15), reduce: reduceMotion), value: model.errorToast)
        .animation(Motion.animation(.easeOut(duration: 0.15), reduce: reduceMotion), value: model.notice)
    }

    /// Whether an offer shows in this window.
    ///
    /// - Parameter offer: The offer.
    /// - Returns: `true` when it was taken here.
    private func belongsHere(_ offer: UndoOffer) -> Bool {
        switch place {
        case .mainWindow:
            return !UndoToastStyle.showsInSettings(offer)
        case .settings:
            return UndoToastStyle.showsInSettings(offer)
        }
    }

    /// Whether an error toast shows in this window.
    ///
    /// - Parameter failure: What failed.
    /// - Returns: `true` when the failed action was taken here.
    private func errorBelongsHere(_ failure: ErrorToast) -> Bool {
        switch place {
        case .mainWindow:
            return !failure.showsInSettings
        case .settings:
            return failure.showsInSettings
        }
    }

    /// The undo toast for an offer.
    ///
    /// - Parameter offer: The offer.
    /// - Returns: The toast.
    private func toast(_ offer: UndoOffer) -> some View {
        let style: UndoToastStyle = UndoToastStyle(offer: offer)
        return HStack(spacing: 12) {
            if let icon = style.icon {
                IconView(icon, color: style.iconColor)
                    .frame(width: Metrics.scaled(16), height: Metrics.scaled(16))
            }
            Text(offer.label)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            if UndoToastStyle.offersUndo(offer) {
                Button {
                    Task { await model.undoFromBar() }
                } label: {
                    Text("Undo")
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Palette.textAccent)
                        .frame(height: Metrics.scaled(18))
                }
                .buttonStyle(.plain)
                Keycap(text: UndoToastStyle.key(in: model.keymap.preset))
            } else if let files = UndoToastStyle.savedFiles(offer) {
                Button {
                    model.showSavedFiles(files)
                } label: {
                    Text(SaveAllText.showInFinder)
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Palette.textAccent)
                        .frame(height: Metrics.scaled(18))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 8)
        .padding(.trailing, 10)
        .padding(.bottom, 8)
        .padding(.leading, 14)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .popoverShadow()
        .padding(.bottom, Self.toastBottom)
        .transition(Motion.transition(.move(edge: .bottom).combined(with: .opacity), reduce: reduceMotion))
    }

    /// The toasts' distance from the window's bottom edge (bottom centre).
    static let toastBottom: CGFloat = 28

    /// The Figma "Error toast" (133:200): the Undo toast's container with
    /// padding 8/14/8/14, 12 apart; icon/alert in status/danger, the message
    /// (Body) and one action (Body Medium, text/accent) when it has one, no keycap.
    ///
    /// - Parameter failure: What failed.
    /// - Returns: The toast.
    private func errorToast(_ failure: ErrorToast) -> some View {
        HStack(spacing: 12) {
            IconView(.alert, color: Palette.danger)
                .frame(width: Metrics.scaled(16), height: Metrics.scaled(16))
            Text(failure.message)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            if let action = failure.action {
                Button {
                    Task { await model.retryErrorToast() }
                } label: {
                    Text(action)
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Palette.textAccent)
                        .frame(height: Metrics.scaled(18))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 14)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .popoverShadow()
        .padding(.bottom, Self.toastBottom)
        .transition(Motion.transition(.move(edge: .bottom).combined(with: .opacity), reduce: reduceMotion))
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
            .transition(Motion.transition(.move(edge: .bottom).combined(with: .opacity), reduce: reduceMotion))
    }
}
