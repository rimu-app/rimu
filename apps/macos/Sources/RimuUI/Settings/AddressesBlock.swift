import RimuCore
import SwiftUI

/// The "ADDRESSES" block of an account's details (Figma 147:14940): the
/// Section header, 8 above a bordered list (radius 10, 1 pt border/subtle).
/// One row per address (padding 9/14/9/12, 8 apart, a 1 pt divider): the
/// address (Body), the display name (Caption, text/tertiary, filling) and
/// "Default" on the default (Caption, text/tertiary). Under the pointer a
/// non-default row gets bg/hover and its links, "Make default" and "Remove"
/// (Body Medium, text/accent; the account's own address has no "Remove").
/// The last row is "Add address", like "Add account".
struct AddressesBlock: View {
    /// The window model.
    let model: AppModel
    /// The account.
    let account: AccountInfo

    /// Header and list.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ADDRESSES")
                .font(Typography.section)
                .tracking(Typography.sectionTracking)
                .foregroundStyle(Palette.textTertiary)
                .frame(height: Metrics.scaled(14))
            VStack(spacing: 0) {
                // By bytes: two spellings of an accented letter are two rows.
                ForEach(SenderAddresses.all(of: account), id: \.rowID) { address in
                    AddressRow(
                        address: address,
                        displayName: address.isMain ? account.displayName : address.displayName,
                        onAction: { action in perform(action, on: address) })
                }
                Button {
                    model.beginAddAddress(for: account.id)
                } label: {
                    HStack(spacing: 8) {
                        IconView(.plus, size: Metrics.scaled(14))
                            .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
                        Text("Add address")
                            .font(Typography.body)
                            .foregroundStyle(Palette.textSecondary)
                            .frame(height: Metrics.scaled(18))
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 8)
                    .padding(.leading, 12)
                    .frame(height: Metrics.scaled(34))
                }
                .buttonStyle(SettingsRowButtonStyle(normal: Palette.window, isSelected: false))
            }
            .frame(width: 616)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        }
    }

    /// Carry out a row link.
    ///
    /// - Parameters:
    ///   - action: The link.
    ///   - address: The row's address.
    private func perform(_ action: AddressAction, on address: SenderAddressInfo) {
        let accountID: Int64 = account.id
        switch action {
        case .makeDefault:
            Task { await model.makeDefaultSender(address.email, account: accountID) }
        case .remove:
            Task { await model.removeSenderAddress(address.email, account: accountID) }
        }
    }
}

/// One address row of the Addresses list.
struct AddressRow: View {
    /// The address.
    let address: SenderAddressInfo
    /// The name shown (the account's display name for its own address).
    let displayName: String
    /// Carries out a link.
    let onAction: (AddressAction) -> Void

    /// Whether the pointer is over the row.
    @State private var hovering: Bool = false

    /// The row with its bottom divider.
    var body: some View {
        HStack(spacing: 8) {
            Text(address.email)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            Text(displayName)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if address.isDefault {
                Text("Default")
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
            } else if hovering {
                ForEach(AddressAction.actions(for: address), id: \.title) { action in
                    Button(action.title) { onAction(action) }
                        .buttonStyle(.plain)
                        .font(Typography.bodyMedium)
                        .foregroundStyle(Palette.textAccent)
                }
            }
        }
        .padding(.vertical, 9)
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(height: Metrics.scaled(37))
        .background(hovering && !address.isDefault ? Palette.hover : Color.clear)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .modifier(AddressActionsModifier(address: address, onAction: onAction))
    }
}

/// Offers a non-default address row's actions (shown only on hover) to VoiceOver.
private struct AddressActionsModifier: ViewModifier {
    /// The address.
    let address: SenderAddressInfo
    /// Carries an action out.
    let onAction: (AddressAction) -> Void

    /// The row with one named action per button.
    ///
    /// - Parameter content: The row.
    /// - Returns: The row with its actions.
    func body(content: Content) -> some View {
        if address.isDefault {
            content
        } else {
            AddressAction.actions(for: address).reduce(AnyView(content)) { view, action in
                AnyView(view.accessibilityAction(named: Text(action.title)) { onAction(action) })
            }
        }
    }
}

extension SenderAddressInfo {
    /// Identifies the address's row in the Addresses list (`SenderAddresses.identity(of:)`).
    var rowID: String {
        SenderAddresses.identity(of: email)
    }
}
