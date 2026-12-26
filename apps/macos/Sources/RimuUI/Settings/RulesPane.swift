import RimuCore
import SwiftUI

/// The Rules pane (Figma 366:44072; without rules 366:44248): "Run on new
/// mail in the Inbox while Rimu is open." (Body, text/secondary) over one
/// bordered list (616 wide, radius 10, a 1 pt border/subtle, 1 pt of
/// padding inside it) of every account's rules, then the row "Add rule".
/// A rule's toggle switches it at once; under the pointer its row shows
/// "Edit" and "Remove"; a double-click edits it; dragging it or its
/// right-click menu changes the order its account's rules run in
/// (`RuleList`). The editor is the dialog `RuleEditorDialog`, drawn over
/// the window.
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
            RuleList(model: model, rules: rules)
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
}
