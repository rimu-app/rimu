import SwiftUI

/// The Figma "Sync banner" above the list during a first or large sync:
/// radius 8, bg/surface, border/subtle, padding 10/12/12/12, 8 apart. The top
/// line says what downloads with the counts at right ("18,204 / 212,880");
/// the bar fills with the fraction (indeterminate before the first count);
/// the caption names the mailbox and says search already works. A sync
/// stopped by the network shows "Paused · will continue" with its counts.
struct FirstSyncBanner: View {
    /// The account's progress.
    let progress: AccountSyncProgress
    /// Accounts that download after this one.
    let waiting: [String]
    /// Animation phase of the indeterminate bar.
    @State private var phase: CGFloat = 0

    /// Title line, bar and caption.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                IconView(progress.phase == .paused ? .cloudOff : .refresh, size: 14)
                Text(title)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let done = progress.done, let total = progress.total {
                    Text("\(SyncProgress.format(done)) / \(SyncProgress.format(total))")
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .monospacedDigit()
                        .foregroundStyle(Palette.textTertiary)
                }
            }
            bar
            Text(caption)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 10)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    /// "Downloading Work, newest first", or "Paused · will continue".
    private var title: String {
        switch progress.phase {
        case .running:
            return "Downloading \(progress.accountName), newest first"
        case .paused:
            return "Paused · will continue"
        }
    }

    /// The mailbox being downloaded, the search note and the accounts next.
    private var caption: String {
        var parts: [String] = []
        switch progress.phase {
        case .running:
            if let mailbox = progress.mailbox {
                parts.append("Now: \(MailboxOrdering.leafName(of: mailbox) == "INBOX" ? "Inbox" : MailboxOrdering.leafName(of: mailbox)).")
            }
        case .paused:
            parts.append("\(progress.accountName) lost the connection; the next sync continues where it stopped.")
        }
        parts.append("Search already covers everything downloaded so far.")
        if !waiting.isEmpty {
            parts.append("\(ListFormatter.localizedString(byJoining: waiting)) start next.")
        }
        return parts.joined(separator: " ")
    }

    /// The 4 pt bar: determinate with counts, else a sliding segment.
    private var bar: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2).fill(Palette.inset)
                if let fraction = progress.fraction {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(progress.phase == .paused ? Palette.textTertiary : Palette.accent)
                        .frame(width: max(4, proxy.size.width * fraction))
                } else {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Palette.accent)
                        .frame(width: proxy.size.width * 0.25)
                        .offset(x: phase * proxy.size.width * 0.75)
                        .onAppear {
                            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                                phase = 1
                            }
                        }
                }
            }
        }
        .frame(height: 4)
        .accessibilityValue(progress.fraction.map { "\(Int($0 * 100)) percent" } ?? "in progress")
    }
}

/// The reading pane after the first sync (Figma "Your newest mail is ready"):
/// the mark, the title, a note and key hints.
struct NewestMailReadyView: View {
    /// Centred column, 10 apart.
    var body: some View {
        VStack(spacing: 10) {
            ShideMark(size: 40)
            Text("Your newest mail is ready")
                .font(Typography.title)
                .tracking(Typography.titleTracking)
                .foregroundStyle(Palette.textPrimary)
            Text("Older mail keeps downloading in the background. Try a search now, or start going through your inbox.")
                .font(Typography.body)
                .foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            HStack(spacing: 14) {
                hint("/", "search")
                hint("j", "next")
                hint("k", "previous")
                hint("⌘K", "all commands")
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// A keycap and what it does.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - action: What it does.
    /// - Returns: The hint.
    private func hint(_ key: String, _ action: String) -> some View {
        HStack(spacing: 5) {
            Keycap(text: key)
            Text(action)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
        }
    }
}
