import SwiftUI

/// The bottom of the sidebar: the aurora line, then the Figma "Sync status"
/// row (26 high, padding 6/8, a 6 pt dot, gap 6, Caption text), a quiet live
/// update line when the connection dropped or sign-in failed (with a Fix
/// action), and an outbox line when mail is waiting or failed.
struct StatusLine: View {
    /// The sync status.
    let status: SyncStatus
    /// The text to show instead of the status's own ("Syncing · 18,204 / 212,880").
    var statusText: String?
    /// The outbox summary ("1 sending · 1 failed"), if any.
    let outboxSummary: String?
    /// The failures with their errors, for the hover text.
    let outboxDetail: String?
    /// Whether any outbox entry failed (drawn in the danger colour).
    let outboxHasFailures: Bool
    /// "Offline, retrying in N s" or "Sign-in failed", if live updates have trouble.
    var pushStatus: String?
    /// Reopens the password step for the account whose sign-in failed, if any.
    var onFixSignIn: (() -> Void)?

    /// Aurora line, sync row and outbox row.
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            AuroraLine()
            row(dot: dotColor, text: statusText ?? status.text, color: Palette.textTertiary)
                .help(statusText ?? status.text)
                .overlay(alignment: .trailing) {
                    // A refused sync sign-in (no live-update line) offers the fix here.
                    if separatePushStatus == nil, let onFixSignIn {
                        Button("Fix…", action: onFixSignIn)
                            .buttonStyle(.link)
                            .font(Typography.caption)
                            .foregroundStyle(Palette.textAccent)
                            .padding(.trailing, 8)
                            .help("Sign in again")
                    }
                }
            if let pushStatus = separatePushStatus {
                HStack(spacing: 6) {
                    Circle()
                        .fill(onFixSignIn == nil ? Palette.warning : Palette.danger)
                        .frame(width: 6, height: 6)
                    Text(pushStatus)
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(Palette.textTertiary)
                        .lineLimit(1)
                    if let onFixSignIn {
                        Button("Fix…", action: onFixSignIn)
                            .buttonStyle(.link)
                            .font(Typography.caption)
                            .foregroundStyle(Palette.textAccent)
                            .help("Sign in again")
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(height: 26)
            }
            if let outboxSummary {
                HStack(spacing: 6) {
                    IconView(.outbox, size: 12, color: outboxHasFailures ? Palette.danger : Palette.textTertiary)
                        .frame(width: 6)
                    Text(outboxSummary)
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(outboxHasFailures ? Palette.danger : Palette.textTertiary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(height: 26)
                .help(outboxDetail ?? outboxSummary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The live-update line, unless it would repeat the sync row.
    ///
    /// When sync and live updates fail for the same reason (a refused
    /// sign-in, typically) both report the same text; one line with the Fix
    /// action is enough.
    private var separatePushStatus: String? {
        StatusLine.separatePushStatus(push: pushStatus, sync: statusText ?? status.text)
    }

    /// Decide whether the live-update text needs its own line.
    ///
    /// - Parameters:
    ///   - push: The live-update text, if any.
    ///   - sync: The text of the sync row.
    /// - Returns: `push` when it says something the sync row does not, else `nil`.
    static func separatePushStatus(push: String?, sync: String) -> String? {
        guard let push, push != sync else {
            return nil
        }
        return push
    }

    /// One status row.
    ///
    /// - Parameters:
    ///   - dot: The dot colour.
    ///   - text: The text.
    ///   - color: The text colour.
    /// - Returns: The row.
    private func row(dot: Color, text: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dot)
                .frame(width: 6, height: 6)
            Text(text)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(color)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(height: 26)
    }

    /// status/success when idle, accent while syncing, warning or danger after a failure.
    private var dotColor: Color {
        switch status {
        case .idle:
            return Palette.success
        case .syncing:
            return Palette.accent
        case .failed(let failure):
            switch failure {
            case .offline:
                return Palette.warning
            case .signIn, .missingSecret, .other:
                return Palette.danger
            }
        }
    }
}
