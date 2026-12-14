import SwiftUI

/// The bottom of the sidebar: the Figma "Sync status"
/// row (26 high, padding 6/8, a 14 pt line icon in text/secondary for the
/// state, gap 6, Caption text; no coloured dots), a quiet live
/// update line when the connection dropped. Waiting mail lives in the
/// Outbox (its sidebar row), not here; offline the sync row reads
/// "Offline · N waiting to send". A refused sign-in replaces the sync row with the
/// Figma "Sidebar status line" (States board): a status naming an account is
/// always two lines (41 high), the account's name and under it its state
/// ("Sign-in expired"), with the alert icon in status/danger and a "Fix" link; one
/// problem, one row. Statuses without an account stay one line. The alert of an account
/// problem is the only coloured indicator.
/// The sync or sign-in row opens Activity (Figma "Activity · entry points"):
/// under the pointer and while pressed it gets bg/hover (radius 6) and
/// text/secondary text; the sign-in row's "Fix" keeps its own action.
/// While offline one row offers "Retry" (Figma "Receive mail · entry
/// points": Caption Medium, text/accent, at the right), which receives mail
/// now: the sync row when it says offline, else the live-update row.
struct StatusLine: View {
    /// The sync status.
    let status: SyncStatus
    /// The text to show instead of the status's own ("Syncing · 18,204 / 212,880").
    var statusText: String?
    /// "Offline, retrying in N s", "Connecting…" or "Sign-in failed", if live updates have trouble.
    var pushStatus: String?
    /// The account whose sign-in was refused, if any.
    var signInAccount: String?
    /// Starts signing in again for that account.
    var onFixSignIn: (() -> Void)?
    /// Opens the Activity window.
    var onOpenActivity: (() -> Void)?
    /// Receives mail now (reconnects at once); offered as "Retry" while offline.
    var onRetry: (() -> Void)?

    /// Sync or sign-in row and live-update row.
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let signInAccount, let onFixSignIn {
                opensActivity(signInRow(account: signInAccount, fix: onFixSignIn))
            } else {
                opensActivity(
                    row(
                        icon: Self.icon(for: status), text: statusText ?? status.text, color: Palette.textTertiary,
                        retry: retryRow == .sync ? onRetry : nil)
                )
                .help(statusText ?? status.text)
            }
            if let pushStatus = separatePushStatus {
                row(
                    icon: Self.pushIcon(for: pushStatus), text: pushStatus, color: Palette.textTertiary,
                    retry: retryRow == .push ? onRetry : nil)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Make a row open Activity when clicked, with the hover and pressed look.
    /// Buttons inside the row (the sign-in "Fix") keep their own action.
    ///
    /// - Parameter row: The row.
    /// - Returns: The clickable row, or the row as is without an action.
    @ViewBuilder
    private func opensActivity(_ row: some View) -> some View {
        if let onOpenActivity {
            StatusLineActivityRow(action: onOpenActivity) { row }
        } else {
            row
        }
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

    /// The row that offers "Retry" now, if any.
    private var retryRow: RetryRow? {
        guard onRetry != nil else {
            return nil
        }
        return Self.retryRow(
            status: status, separatePush: separatePushStatus, signInShown: signInAccount != nil && onFixSignIn != nil)
    }

    /// A row that can offer "Retry".
    enum RetryRow: Equatable {
        /// The sync row.
        case sync
        /// The live-update row.
        case push
    }

    /// Decide which row offers "Retry": only offline rows do (waiting does
    /// not fix a refused sign-in), and only one row at a time, the sync row
    /// first. The sign-in row replaces the sync row and has "Fix" instead.
    ///
    /// - Parameters:
    ///   - status: The sync status shown.
    ///   - separatePush: The live-update row's text, if that row is shown.
    ///   - signInShown: Whether the sign-in row replaces the sync row.
    /// - Returns: The row, or `nil` when nothing is offline.
    static func retryRow(status: SyncStatus, separatePush: String?, signInShown: Bool) -> RetryRow? {
        if !signInShown, case .failed(.offline) = status {
            return .sync
        }
        if let separatePush, separatePush != PushCoordinator.signInFailedText {
            return .push
        }
        return nil
    }

    /// The state line under the account's name when its sign-in was refused.
    static let signInState: String = "Sign-in expired"
    /// The height of one Caption line (Figma line height 14).
    static var captionLineHeight: CGFloat { Metrics.scaled(14) }
    /// The size of the alert icon in a row naming an account.
    static var accountIconSize: CGFloat { Metrics.scaled(14) }
    /// The gap between the account's name and its state.
    static let accountLineGap: CGFloat = 1
    /// The height of a row naming an account: padding 6, two lines 1 apart, padding 6.
    static var accountRowHeight: CGFloat { 6 + captionLineHeight * 2 + accountLineGap + 6 }

    /// What the two-line account row says as one phrase, for the tooltip
    /// (the name may be cut) and for VoiceOver.
    ///
    /// - Parameters:
    ///   - account: The account's name.
    ///   - state: The state line ("Sign-in expired").
    /// - Returns: "<Account>, <State>".
    static func accountRowLabel(account: String, state: String) -> String {
        "\(account), \(state)"
    }

    /// The sign-in row, after the Figma "Sync status, account problem".
    ///
    /// - Parameters:
    ///   - account: The account's name.
    ///   - fix: Starts signing in again.
    /// - Returns: The row.
    private func signInRow(account: String, fix: @escaping () -> Void) -> some View {
        accountRow(color: Palette.danger, account: account, state: Self.signInState, fix: fix)
    }

    /// A row naming an account, always two lines (Figma "Sync status, account
    /// problem", 41 high): the alert icon (14 pt, lines only) level with the top of the name, the
    /// account's name (Caption, text/secondary, one line, cut at the end),
    /// 1 below it the state (Caption, text/tertiary), and "Fix" (Caption
    /// Medium, text/accent) at the right, centred vertically; 6 apart.
    ///
    /// - Parameters:
    ///   - color: The icon's colour.
    ///   - account: The account's name.
    ///   - state: The account's state, capitalised, without the name.
    ///   - fix: Starts fixing the problem.
    /// - Returns: The row.
    private func accountRow(color: Color, account: String, state: String, fix: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 6) {
            IconView(.alert, size: Self.accountIconSize, color: color)
                .frame(maxHeight: .infinity, alignment: .top)
            VStack(alignment: .leading, spacing: Self.accountLineGap) {
                StatusRowText(text: account, color: Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: Self.captionLineHeight)
                StatusRowText(text: state, color: Palette.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: Self.captionLineHeight)
            }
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
        .frame(height: Self.accountRowHeight)
        .help(Self.accountRowLabel(account: account, state: state))
    }

    /// One one-line status row (Figma "Sidebar status line", 26 high): the
    /// state's icon at 14 pt with text/secondary lines (no status colour),
    /// centred vertically, 6 before the text; while offline "Retry" (Caption
    /// Medium, text/accent) at the right, 6 after the text.
    ///
    /// - Parameters:
    ///   - icon: The state's icon.
    ///   - text: The text.
    ///   - color: The text colour.
    ///   - retry: Receives mail now; `nil` for a row without "Retry".
    /// - Returns: The row.
    private func row(icon: Icon, text: String, color: Color, retry: (() -> Void)? = nil) -> some View {
        HStack(spacing: 6) {
            IconView(icon, size: Self.statusIconSize, color: Palette.textSecondary)
            StatusRowText(text: text, color: color)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            if let retry {
                Button(action: retry) {
                    Text("Retry")
                        .font(Typography.captionMedium)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(Palette.textAccent)
                }
                .buttonStyle(.plain)
                .help("Receive mail now (⌘R)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(height: Metrics.scaled(26))
    }

    /// The size of a one-line row's icon.
    static var statusIconSize: CGFloat { Metrics.scaled(14) }

    /// The icon of a one-line sync row: a check when up to date, refresh
    /// (not spinning) while syncing and before the first round, cloud-off
    /// when offline, the alert for the other failures.
    ///
    /// - Parameter status: The sync status.
    /// - Returns: The icon.
    static func icon(for status: SyncStatus) -> Icon {
        switch status {
        case .idle(let lastSynced):
            return lastSynced == nil ? .refresh : .check
        case .syncing:
            return .refresh
        case .failed(let failure):
            switch failure {
            case .offline:
                return .cloudOff
            case .signIn, .missingSecret, .other:
                return .alert
            }
        }
    }

    /// The icon of the live-update row: the alert for a refused sign-in,
    /// cloud-off for its other texts ("Offline, retrying in N s", "Connecting…").
    ///
    /// - Parameter text: The live-update text.
    /// - Returns: The icon.
    static func pushIcon(for text: String) -> Icon {
        text == PushCoordinator.signInFailedText ? .alert : .cloudOff
    }
}

/// Whether a status row is under the pointer or pressed (its text turns text/secondary).
private struct StatusRowHighlightKey: EnvironmentKey {
    /// Not highlighted by default.
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    /// Whether the enclosing status row is under the pointer or pressed.
    var statusRowHighlighted: Bool {
        get { self[StatusRowHighlightKey.self] }
        set { self[StatusRowHighlightKey.self] = newValue }
    }
}

/// A status row's Caption text: its own colour, text/secondary while the row
/// is highlighted.
struct StatusRowText: View {
    /// The text.
    let text: String
    /// The colour when not highlighted.
    let color: Color
    /// Whether the row is under the pointer or pressed.
    @Environment(\.statusRowHighlighted) private var highlighted: Bool

    /// The text.
    var body: some View {
        Text(text)
            .font(Typography.caption)
            .tracking(Typography.captionTracking)
            .foregroundStyle(highlighted ? Palette.textSecondary : color)
    }
}

/// A status row that opens Activity: the whole row is the click target;
/// under the pointer and while pressed it gets bg/hover, radius 6.
struct StatusLineActivityRow<Content: View>: View {
    /// Opens Activity.
    let action: () -> Void
    /// The row.
    @ViewBuilder let content: () -> Content
    /// Whether the pointer is over the row.
    @State private var hovering: Bool = false
    /// Whether the row is pressed.
    @State private var pressed: Bool = false

    /// The row with its click target.
    var body: some View {
        content()
            .environment(\.statusRowHighlighted, hovering || pressed)
            .background(
                hovering || pressed ? Palette.hover : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in pressed = true }
                    .onEnded { value in
                        pressed = false
                        if abs(value.translation.width) < 4 && abs(value.translation.height) < 4 {
                            action()
                        }
                    }
            )
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}
