import RimuCore
import SwiftUI

/// The lock after the From address and the signed mark (Figma "71 · Sending
/// encrypted mail", "The lock"): open (`icon/lock-open`, text/tertiary;
/// text/primary on bg/hover under the pointer) the message goes out
/// unencrypted, closed (`icon/lock`, status/success) it goes encrypted, and
/// `icon/lock-alert` in status/danger on status/danger-soft says it cannot be
/// sent like this. A click or `⌥⌘E` opens and closes it. Half a second over a
/// closed lock shows whose keys are used (`EncryptionKeysPopover`). 14 pt in
/// the compose window, 16 pt in the quick reply. Nothing is drawn for a
/// sending address without a key.
struct EncryptionLockButton: View {
    /// The draft.
    let model: ComposeModel
    /// The icon's edge, before text scaling.
    let size: CGFloat
    /// The edge of the lock that the popover's same edge goes by.
    let popoverEdge: HorizontalEdge
    /// Opens or closes the lock.
    let onToggle: () -> Void

    /// Whether the pointer is over the lock.
    @State private var isOver: Bool = false
    /// Whether the popover shows.
    @State private var showsKeys: Bool = OutgoingEncryptionSnapshotSample.showsKeys
    /// Opens or closes the popover after a moment.
    @State private var hover: Task<Void, Never>?

    /// How far the popover reaches past the lock's edge.
    static let popoverOutset: CGFloat = 12
    /// How long the pointer rests on the lock before the popover shows.
    static let delay: Duration = .milliseconds(500)
    /// How long the popover stays once the pointer left, so it can be reached.
    static let grace: Duration = .milliseconds(200)

    /// The lock with its popover.
    var body: some View {
        if let lock = model.encryptionLock {
            Button(action: onToggle) { icon(lock) }
                .buttonStyle(.plain)
                .fixedSize()
                .help(lock == .open ? OutgoingEncryptionText.encrypt : "")
                .accessibilityLabel(OutgoingEncryptionText.encrypt)
                .accessibilityValue(Self.accessibilityValue(of: lock))
                .accessibilityAddTraits(.isToggle)
                .onHover { inside in
                    isOver = inside
                    pointerMoved(inside: inside)
                }
                .anchorPreference(key: EncryptionKeysCardKey.self, value: .bounds) { [card = keysCard(lock)] bounds in
                    card.map { card in
                        EncryptionKeysCard(
                            lock: bounds,
                            hanging: EncryptionKeysHanging(
                                edge: popoverEdge, outset: Self.popoverOutset, iconHeight: Metrics.scaled(size)),
                            content: card)
                    }
                }
                .onDisappear { hover?.cancel() }
        }
    }

    /// The popover for the window to draw (`drawsEncryptionKeys`).
    ///
    /// - Parameter lock: The lock.
    /// - Returns: The popover; `nil` while it is closed or there is nobody to list.
    private func keysCard(_ lock: EncryptionLock) -> AnyView? {
        guard showsKeys, lock != .open, let check = model.encryption.check, !model.encryptedRecipients.isEmpty else {
            return nil
        }
        return AnyView(
            EncryptionKeysPopover(
                kind: check.kind, people: model.encryptedRecipients, name: { model.recipientName(of: $0) }
            )
            .onHover { pointerMoved(inside: $0) })
    }

    /// The icon on its ground. The hover ground is drawn around the icon
    /// without moving it; the red one takes its place in the row, as drawn.
    ///
    /// - Parameter lock: The lock.
    /// - Returns: The icon.
    @ViewBuilder
    private func icon(_ lock: EncryptionLock) -> some View {
        let edge: CGFloat = Metrics.scaled(size)
        let shape: RoundedRectangle = RoundedRectangle(cornerRadius: 5, style: .continuous)
        switch lock {
        case .open:
            IconView(.lockOpen, size: edge, color: isOver ? Palette.textPrimary : Palette.textTertiary)
                .background { shape.fill(isOver ? Palette.hover : Color.clear).padding(-5) }
                .contentShape(Rectangle().inset(by: -4))
        case .closed:
            IconView(.lock, size: edge, color: Palette.success)
                .contentShape(Rectangle().inset(by: -4))
        case .blocked:
            IconView(.lockAlert, size: edge, color: Palette.danger, facetColor: Palette.danger)
                .padding(.vertical, 2)
                .padding(.horizontal, 3)
                .background(Palette.dangerSoft, in: shape)
                .contentShape(Rectangle())
        }
    }

    /// Show the popover once the pointer rested on the lock, or hide it once
    /// it left both.
    ///
    /// - Parameter inside: Whether the pointer is over the lock or the popover.
    private func pointerMoved(inside: Bool) {
        hover?.cancel()
        guard inside != showsKeys else {
            return
        }
        hover = Task { @MainActor in
            try? await Task.sleep(for: inside ? Self.delay : Self.grace)
            if !Task.isCancelled {
                showsKeys = inside
            }
        }
    }

    /// What VoiceOver says of the lock.
    ///
    /// - Parameter lock: The lock.
    /// - Returns: "Off", "On" or "On, can't be sent".
    static func accessibilityValue(of lock: EncryptionLock) -> String {
        switch lock {
        case .open: return "Off"
        case .closed: return "On"
        case .blocked: return "On, can’t be sent"
        }
    }
}
