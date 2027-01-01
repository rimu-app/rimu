import RimuCore
import SwiftUI

/// The "Recipients" row (39:152): padding 8/12/8/8, a 1 pt border/subtle
/// bottom line; the mode button, "To" with its chips, "Cc" with its chips
/// when there are Cc recipients (or its input is open), "Bcc" with its
/// chips when there are Bcc recipients (459:54489), the "+" that turns
/// into an address input, the "Cc" link (Callout, text/accent) while there
/// is no Cc, and the From control at the right end of the first line. Items
/// are 8 apart and wrap onto further lines 6 apart (`RecipientsRowLayout`).
/// After a send without recipients "To" and "Add a recipient" are
/// status/danger, with the input open after them. While recipients are
/// dragged, To, Cc and Bcc all show, each with a place to drop them.
struct QuickReplyRecipientsRow: View {
    /// The main window model.
    let model: AppModel
    /// The quick reply.
    let quick: QuickReplyModel
    /// The mode button's frame (global), for the mode menu.
    @State private var modeFrame: CGRect = .zero

    /// The row.
    var body: some View {
        let compose: ComposeModel = quick.compose
        let showsCc: Bool = quick.showsRecipients(.cc)
        RecipientsRowLayout {
            // Raised so the menus and suggestions they open draw over the
            // items placed after them (chips wrapped onto the next line).
            modeButton
                .zIndex(1)
            label(.to, color: compose.needsRecipient ? Palette.danger : Palette.textTertiary)
            if compose.needsRecipient {
                Text("Add a recipient")
                    .font(Typography.callout)
                    .foregroundStyle(Palette.danger)
                    .fixedSize()
            }
            chips(.to)
            slot(.to)
            if quick.addressInput == .to {
                QuickReplyAddressInput(quick: quick, field: .to)
                    .zIndex(1)
            }
            if showsCc {
                label(.cc)
                chips(.cc)
                slot(.cc)
                if quick.addressInput == .cc {
                    QuickReplyAddressInput(quick: quick, field: .cc)
                        .zIndex(1)
                }
            }
            if quick.showsRecipients(.bcc) {
                label(.bcc)
                chips(.bcc)
                slot(.bcc)
                if quick.addressInput == .bcc {
                    QuickReplyAddressInput(quick: quick, field: .bcc)
                        .zIndex(1)
                }
            }
            if quick.addressInput == nil, compose.recipientDrag == nil {
                IconButtonPlain(icon: .plus, title: "Add a recipient") {
                    quick.openAddressInput(.to)
                }
            }
            if quick.addressInput == nil, !showsCc {
                Button("Cc") {
                    quick.openAddressInput(.cc)
                }
                .buttonStyle(.plain)
                .font(Typography.callout)
                .foregroundStyle(Palette.textAccent)
                .fixedSize()
                .accessibilityLabel("Add Cc")
            }
            QuickReplyFromControl(quick: quick)
        }
        .frame(minHeight: Metrics.scaled(26))
        .recipientDragging(compose, radius: QuickReplyChip.radius) { QuickReplyChip(chip: $0, isLifted: true) {} }
        .padding(.top, 8)
        .padding(.bottom, 8)
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
        .zIndex(1)
        .onAppear {
            if quick.takesRecipientFirst {
                quick.openAddressInput(.to)
            }
        }
    }

    /// The mode button (39:153): bg/inset, radius 6, padding 4/6/4/8, 6
    /// apart: the mode's icon, its label (Body Medium) and a chevron. It
    /// opens the mode menu directly under it, left-aligned, 4 below.
    private var modeButton: some View {
        Button {
            quick.toggleModeMenu()
        } label: {
            HStack(spacing: 6) {
                IconView(QuickReplyRecipientsRow.icon(for: quick.mode))
                Text(quick.mode.label)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .frame(height: Metrics.scaled(18))
                IconView(.chevronDown, color: Palette.textTertiary)
            }
            .padding(.top, 4)
            .padding(.bottom, 4)
            .padding(.leading, 8)
            .padding(.trailing, 6)
            .background(Palette.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .menuOpenerAccessibility(isOpen: quick.modeMenu != nil)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { modeFrame = $0 }
        .overlay(alignment: .topLeading) {
            if let menu = quick.modeMenu {
                QuickReplyModeMenuView(model: model, quick: quick, menu: menu, anchor: modeFrame)
                    .fixedSize()
                    .offset(y: modeFrame.height + 4)
            }
        }
        .accessibilityLabel("Mode: \(quick.mode.label)")
    }

    /// A field label ("To", "Cc", "Bcc"): Callout, text/tertiary (To turns
    /// status/danger while a recipient is missing).
    ///
    /// - Parameters:
    ///   - field: The field.
    ///   - color: Its colour.
    /// - Returns: The label view.
    private func label(_ field: AddressField, color: Color = Palette.textTertiary) -> some View {
        Text(field.label)
            .font(Typography.callout)
            .foregroundStyle(color)
            .fixedSize()
            .recipientZone(.label(field), of: quick.compose)
    }

    /// Where dragged recipients drop at the end of a field (751:110105): an
    /// empty place, 60 by 22, that becomes a dashed outline, 130 by 30, while
    /// they would drop there. The field they come from has none.
    ///
    /// - Parameter field: The field.
    /// - Returns: The place, while recipients are dragged.
    @ViewBuilder
    private func slot(_ field: AddressField) -> some View {
        if let drag = quick.compose.recipientDrag, drag.carried.field != field {
            Group {
                if drag.target == field {
                    RecipientDropOutline()
                        .frame(width: Metrics.scaled(130), height: Metrics.scaled(30))
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Palette.inset)
                        .frame(width: Metrics.scaled(60), height: Metrics.scaled(22))
                }
            }
            .recipientZone(.slot(field), of: quick.compose)
        }
    }

    /// How the recipients act: a field takes the keyboard with its address
    /// input, and a drag closes the input.
    private var interaction: RecipientInteraction {
        RecipientInteraction(
            model: quick.compose,
            takeKeyboard: { quick.openAddressInput($0) },
            beginDrag: { quick.beginRecipientDrag(at: $0, in: $1, grab: $2, point: $3) },
            dropped: { _, _ in })
    }

    /// The chips of one address field, each its own item of the row.
    ///
    /// - Parameter field: The field.
    /// - Returns: The chips.
    private func chips(_ field: AddressField) -> some View {
        let compose: ComposeModel = quick.compose
        return ForEach(Array(compose.chips(in: field).enumerated()), id: \.offset) { index, chip in
            let isSelected: Bool = compose.selectedRecipients(in: field).contains(index)
            QuickReplyChip(chip: chip, isSelected: isSelected, lacksKey: compose.lacksKey(chip)) {
                compose.removeChip(at: index, in: field)
            }
            .fixedSize()
            .recipient(
                interaction, chip: chip, at: index, in: field, buttonWidth: QuickReplyChip.removeButtonWidth)
            .recipientZone(.chip(field, index), of: compose)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .recipientMoveActions(interaction, at: index, in: field)
        }
    }

    /// The icon of a mode.
    ///
    /// - Parameter mode: The mode.
    /// - Returns: Its icon.
    static func icon(for mode: QuickReplyMode) -> Icon {
        switch mode {
        case .reply:
            return .reply
        case .replyAll:
            return .replyAll
        case .forward:
            return .forward
        }
    }
}

/// The From control at the right end of the recipients row's first line:
/// "From" (Callout, text/tertiary), the account icon, the sending address
/// (Body, truncating in the middle when the row is narrow) and a chevron,
/// 8 apart, and the signed mark (16 pt) after them when the reply will be
/// signed, then the lock when it can be encrypted (`EncryptionLockButton`). With more than one address it opens the compose From menu (400
/// wide) under it, right-aligned with the box's right edge, 4 below.
struct QuickReplyFromControl: View {
    /// The quick reply.
    let quick: QuickReplyModel
    /// The control's frame (global), for the menu.
    @State private var frame: CGRect = .zero

    /// The box's right padding of the row: the menu's right edge is the box's.
    static let rowTrailingPadding: CGFloat = EncryptionLockButton.popoverOutset

    /// The control.
    var body: some View {
        let compose: ComposeModel = quick.compose
        HStack(spacing: 8) {
            Text("From")
                .font(Typography.callout)
                .foregroundStyle(Palette.textTertiary)
                .fixedSize()
            Button {
                if compose.fromMenu == nil {
                    compose.openFromMenu()
                } else {
                    compose.closeFromMenu()
                }
            } label: {
                HStack(spacing: 8) {
                    if compose.accounts.contains(where: { $0.id == compose.draft.accountID }) {
                        AccountIconView(accountID: compose.draft.accountID)
                    }
                    Text(compose.currentFrom?.email ?? "")
                        .font(Typography.body)
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(height: Metrics.scaled(18))
                    IconView(.chevronDown, color: Palette.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!compose.canChooseFrom)
            .help(compose.currentFrom?.email ?? "")
            .accessibilityLabel("From")
            .accessibilityValue(compose.currentFrom?.email ?? "")
            .menuOpenerAccessibility(isOpen: compose.fromMenu != nil)
            if compose.showsSignedMark {
                SignedMark(size: 16)
            }
            // The popover's right edge is the box's, as the From menu's.
            EncryptionLockButton(model: compose, size: 16, popoverEdge: .trailing) {
                Task { await quick.toggleEncryption() }
            }
        }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame = $0 }
        .overlay(alignment: .topTrailing) {
            if let menu = compose.fromMenu {
                QuickReplyFromMenu(quick: quick, menu: menu, anchor: frame)
                    .fixedSize()
                    .offset(x: Self.rowTrailingPadding, y: frame.height + 4)
            }
        }
    }
}

/// The compose From menu under the box's From control; choosing an address
/// also swaps the signature in the reply's tail. A click away closes it.
struct QuickReplyFromMenu: View {
    /// The quick reply.
    let quick: QuickReplyModel
    /// The menu.
    let menu: FromMenu
    /// The From control's frame (global), where a click is not "away".
    let anchor: CGRect
    /// Closes the menu on a click away.
    @State private var clicks: OutsideClickMonitor = OutsideClickMonitor()

    /// The compose From menu.
    var body: some View {
        FromMenuView(model: quick.compose, menu: menu) { accountID, email in
            quick.chooseFrom(accountID: accountID, email: email)
        }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
            clicks.insideFrames = [frame, anchor]
        }
        .background(WindowReader { clicks.window = $0 })
        .onAppear { clicks.start { [quick] in quick.compose.closeFromMenu() } }
        .onDisappear { clicks.stop() }
    }
}
