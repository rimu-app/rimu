import SwiftUI

/// The bottom of the sidebar: the aurora line, then the Figma "Sync status"
/// row (26 high, padding 6/8, a 6 pt dot, gap 6, Caption text), a quiet live
/// update line when the connection dropped, and an outbox line when mail is
/// waiting or failed. A refused sign-in replaces the sync row with the
/// Figma "Sidebar status line" (States board): a status/danger dot,
/// "<Account> · sign-in expired" and a "Fix" link; one problem, one line.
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
    /// The account whose sign-in was refused, if any.
    var signInAccount: String?
    /// Starts signing in again for that account.
    var onFixSignIn: (() -> Void)?

    /// Aurora line, sync or sign-in row, live-update row and outbox row.
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            AuroraLine()
            if let signInAccount, let onFixSignIn {
                signInRow(account: signInAccount, fix: onFixSignIn)
            } else {
                row(dot: dotColor, text: statusText ?? status.text, color: Palette.textTertiary)
                    .help(statusText ?? status.text)
            }
            if let pushStatus = separatePushStatus {
                row(dot: Palette.warning, text: pushStatus, color: Palette.textTertiary)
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

    /// The live-update line, unless it would repeat another line.
    private var separatePushStatus: String? {
        StatusLine.separatePushStatus(
            push: pushStatus, sync: statusText ?? status.text, signInShown: signInAccount != nil && onFixSignIn != nil)
    }

    /// Decide whether the live-update text needs its own line: not when it
    /// repeats the sync row, and not for a refused sign-in when the sign-in
    /// line already shows it (one problem, one line).
    ///
    /// - Parameters:
    ///   - push: The live-update text, if any.
    ///   - sync: The text of the sync row.
    ///   - signInShown: Whether the sign-in line is shown.
    /// - Returns: `push` when it says something else, else `nil`.
    static func separatePushStatus(push: String?, sync: String, signInShown: Bool) -> String? {
        guard let push, push != sync else {
            return nil
        }
        if signInShown && push == PushCoordinator.signInFailedText {
            return nil
        }
        return push
    }

    /// "<Account> · sign-in expired".
    ///
    /// - Parameter account: The account's name.
    /// - Returns: The text.
    static func signInText(account: String) -> String {
        "\(account) · sign-in expired"
    }

    /// The sign-in line: a 6 pt status/danger dot, the text (Caption,
    /// text/tertiary, filling) and "Fix" (Caption Medium, text/accent), 6 apart.
    ///
    /// - Parameters:
    ///   - account: The account's name.
    ///   - fix: Starts signing in again.
    /// - Returns: The row.
    private func signInRow(account: String, fix: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Palette.danger)
                .frame(width: 6, height: 6)
            Text(Self.signInText(account: account))
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: fix) {
                Text("Fix")
                    .font(Typography.captionMedium)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textAccent)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(height: 26)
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
