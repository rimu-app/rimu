import SwiftUI

/// The Activity window's scrolling body (Figma "Body"): padding 16/20/0/20,
/// 8 apart. The RUNNING section (one "Activity progress" per operation, or
/// "Nothing running"), an 8 pt gap, then one "LOG · <day>" header per day
/// with its rows, newest first; error rows open their details below them.
/// The filter decides which parts show.
struct ActivityLogView: View {
    /// The window model.
    let model: AppModel
    /// Copies an error's details.
    let onCopyDetails: (ActivityEntry) -> Void

    /// The body.
    var body: some View {
        let log: ActivityLog = model.activity
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 8) {
                if log.showsRunning {
                    header("RUNNING")
                    running
                    gap
                }
                if log.showsLog {
                    let sections: [ActivitySection] = log.sections()
                    if sections.isEmpty {
                        header(log.emptyTitle())
                        quietLine("No activity yet")
                    }
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                        if index > 0 {
                            gap
                        }
                        header(section.title)
                        rows(section.entries)
                    }
                }
            }
            .padding(.top, 16)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.automatic)
    }

    /// The running operations, or "Nothing running".
    @ViewBuilder
    private var running: some View {
        let operations: [ActivityOperation] = model.activity.visibleOperations(model.activityOperations)
        if operations.isEmpty {
            quietLine("Nothing running")
        }
        ForEach(operations) { operation in
            ActivityProgressView(operation: operation, dotIndex: model.accountIndex(operation.accountID))
        }
    }

    /// One day's rows (Figma "Log": no gap between rows).
    ///
    /// - Parameter entries: The entries, newest first.
    /// - Returns: The rows with any open details.
    private func rows(_ entries: [ActivityEntry]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { entry in
                let expanded: Bool = model.activity.isExpanded(entry.id)
                ActivityRowView(
                    entry: entry, dotIndex: model.accountIndex(entry.accountID), isExpanded: expanded,
                    onToggleDetails: { model.activity.toggleDetails(entry.id) })
                if expanded {
                    ActivityErrorDetailsView(
                        entry: entry,
                        onFix: { fix(entry) },
                        onCopy: { onCopyDetails(entry) })
                }
            }
        }
    }

    /// Start the same sign-in fix as the sidebar's "Fix".
    ///
    /// - Parameter entry: The error entry.
    private func fix(_ entry: ActivityEntry) {
        guard let accountID = entry.accountID else {
            return
        }
        model.beginSignInFix(for: accountID)
    }

    /// A section header (Section style, text/tertiary, 14 high).
    ///
    /// - Parameter title: The header.
    /// - Returns: The header.
    private func header(_ title: String) -> some View {
        Text(title)
            .font(Typography.section)
            .tracking(Typography.sectionTracking)
            .foregroundStyle(Palette.textTertiary)
            .frame(height: Metrics.scaled(14))
    }

    /// A quiet line: Body text/tertiary, padding 4/0/4/12.
    ///
    /// - Parameter text: The text.
    /// - Returns: The line.
    private func quietLine(_ text: String) -> some View {
        Text(text)
            .font(Typography.body)
            .foregroundStyle(Palette.textTertiary)
            .padding(.vertical, 4)
            .padding(.leading, 12)
            .frame(height: Metrics.scaled(26))
    }

    /// The 8 pt "Gap" between sections.
    private var gap: some View {
        Color.clear.frame(width: 1, height: 8)
    }
}
