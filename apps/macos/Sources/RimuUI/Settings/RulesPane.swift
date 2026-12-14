import RimuCore
import SwiftUI

/// The Rules pane (Figma 366:44072; without rules 366:44248): "Run on new
/// mail in the Inbox while Rimu is open." (Body, text/secondary) over one
/// bordered list (616 wide, radius 10, a 1 pt border/subtle, 1 pt of
/// padding inside it) of every account's rules, then the row "Add rule".
/// A rule's toggle switches it at once; under the pointer its row shows
/// "Edit" and "Remove"; a double-click edits it. The editor is the dialog
/// `RuleEditorDialog`, drawn over the window.
///
/// Under the rules, while any sender is blocked (Figma 481:57037):
/// "BLOCKED SENDERS", the blocked addresses A to Z in a bordered list like
/// Remote content's (each with "Remove", which applies at once and offers
/// undo; above 8 senders the "Filter senders" field sits 8 above the list),
/// and the caption "Mail from these addresses goes to Spam when Rimu
/// receives it." With no blocked sender the section is not shown.
struct RulesPane: View {
    /// The window model (the actions).
    let model: AppModel
    /// The rules.
    let rules: RulesModel
    /// The blocked senders.
    @Bindable var blocked: BlockedSendersModel

    /// The pane.
    var body: some View {
        SettingsPanel(title: SettingsPane.rules.title) {
            if let banner = blocked.removalFailureBanner {
                StatusBanner(content: banner) {
                    Task { await model.retryBlockedSenderRemoval() }
                }
            }
            Text("Run on new mail in the Inbox while Rimu is open.")
                .font(Typography.body)
                .foregroundStyle(Palette.textSecondary)
                .frame(height: Metrics.scaled(18))
            list
            if !blocked.addresses.isEmpty {
                Text("BLOCKED SENDERS")
                    .font(Typography.section)
                    .tracking(Typography.sectionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: Metrics.scaled(14))
                VStack(alignment: .leading, spacing: 8) {
                    if blocked.showsFilterField {
                        SendersFilterField(text: $blocked.filterText)
                    }
                    blockedList
                }
                Text("Mail from these addresses goes to Spam when Rimu receives it.")
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: Metrics.scaled(14))
            }
        }
        .task {
            await rules.load()
            await blocked.load()
        }
        .onDisappear { blocked.paneClosed() }
    }

    /// The bordered list of the matching blocked senders, rows divided by
    /// 1 pt border/subtle lines, or the "No matches" row.
    private var blockedList: some View {
        let visible: [String] = blocked.visibleAddresses
        return VStack(spacing: 0) {
            if visible.isEmpty {
                RemoteSenderNoMatchesRow()
            }
            ForEach(Array(visible.enumerated()), id: \.element) { index, address in
                RemoteSenderRow(address: address, isLast: index == visible.count - 1) {
                    Task { await model.removeBlockedSender(address) }
                }
            }
        }
        .frame(width: 616)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
    }

    /// The rules and "Add rule" in their bordered list.
    private var list: some View {
        VStack(spacing: 0) {
            ForEach(model.ruleRows) { row in
                RuleRow(
                    row: row,
                    showsLinks: rules.snapshotHoveredRuleID == row.id,
                    onToggle: { enabled in Task { await model.setRuleEnabled(row.id, enabled: enabled) } },
                    onEdit: { model.beginEditRule(row.id) },
                    onRemove: { Task { await model.removeRule(row.id) } })
            }
            Button {
                model.beginAddRule()
            } label: {
                HStack(spacing: 8) {
                    IconView(.plus, size: Metrics.scaled(14))
                        .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
                    Text("Add rule")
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
        .padding(2)
        .frame(width: 616)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
    }
}

/// A rule's row (Figma 366:44189, under the pointer 366:44203): 54 high
/// with its 1 pt bottom border/subtle, padding 10/14/10/12, 10 apart; the
/// account icon, the name (Body Medium; text/secondary when the rule is
/// off) 1 over the summary (Caption, text/tertiary), and the toggle. Under
/// the pointer: bg/hover and the links "Edit" and "Remove" (Body Medium,
/// text/accent) before the toggle.
struct RuleRow: View {
    /// The rule with its account's position and summary.
    let row: RuleListRow
    /// Whether the links show without the pointer (development snapshots).
    var showsLinks: Bool = false
    /// Switches the rule on or off.
    let onToggle: (Bool) -> Void
    /// Opens the editor on the rule.
    let onEdit: () -> Void
    /// Removes the rule.
    let onRemove: () -> Void

    /// Whether the pointer is over the row.
    @State private var hovering: Bool = false

    /// The row with its bottom divider.
    var body: some View {
        let highlighted: Bool = hovering || showsLinks
        HStack(spacing: 10) {
            if let index = row.accountIndex {
                AccountIconView(index: index)
            } else {
                Color.clear.frame(width: 16, height: 16)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(row.rule.name)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(row.rule.enabled ? Palette.textPrimary : Palette.textSecondary)
                    .frame(height: Metrics.scaled(18))
                Text(row.summary)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: Metrics.scaled(14))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if highlighted {
                link("Edit", action: onEdit)
                link("Remove", action: onRemove)
            }
            RimuToggle(isOn: Binding(get: { row.rule.enabled }, set: { onToggle($0) }), label: row.rule.name)
        }
        .padding(.top, 10)
        .padding(.bottom, 11)
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(height: Metrics.scaled(54))
        .background(highlighted ? Palette.hover : Color.clear)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: onEdit)
    }

    /// A text link of the row.
    ///
    /// - Parameters:
    ///   - title: "Edit" or "Remove".
    ///   - action: What it does.
    /// - Returns: The link.
    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Typography.bodyMedium)
                .foregroundStyle(Palette.textAccent)
                .frame(height: Metrics.scaled(18))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) \(row.rule.name)")
    }
}
