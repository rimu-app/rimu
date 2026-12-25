import SwiftUI

/// The Figma "Sync banner" above the list during a first or large sync:
/// radius 8, bg/surface, border/subtle, padding 10/12/12/12, 8 apart. The top
/// line says what downloads with the counts at right ("18,204 / 212,880");
/// the bar fills with the fraction (indeterminate before the first count);
/// the caption gives the downloaded and remaining counts, added up over
/// every account that is downloading. A sync stopped by the network shows
/// "Download paused" with its counts.
struct FirstSyncBanner: View {
    /// The progress of every downloading account, added up.
    let progress: CombinedSyncProgress
    /// Where the indeterminate bar's segment rests in turn: at the left end
    /// (0) and at the right end (1), moving 1.2 s each way.
    private static let slidePhases: [CGFloat] = [0, 1]

    /// Title line, bar and caption.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                IconView(progress.phase == .paused ? .cloudOff : .refresh, size: Metrics.scaled(14))
                Text(title)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
            }
            bar
            if let caption {
                Text(caption)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
            }
        }
        .padding(.top, 10)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    /// "Downloading messages", or "Download paused".
    private var title: String {
        switch progress.phase {
        case .running:
            return "Downloading messages"
        case .paused:
            return "Download paused"
        }
    }

    /// How many messages are downloaded and how many remain, or nothing
    /// while the server's count is not known. Only those two numbers: they
    /// say how long the download goes on, and a short line stays readable
    /// while it changes. The Activity window has the details.
    private var caption: String? {
        guard let done = progress.done, let total = progress.total else {
            return nil
        }
        return FirstSyncBanner.counts(done: done, total: total)
    }

    /// The counts line of the banner.
    ///
    /// - Parameters:
    ///   - done: Messages downloaded so far.
    ///   - total: Messages on the server.
    /// - Returns: For example "18,204 downloaded · 194,676 remaining".
    static func counts(done: UInt64, total: UInt64) -> String {
        let remaining: UInt64 = total > done ? total - done : 0
        return "\(SyncProgress.format(done)) downloaded · \(SyncProgress.format(remaining)) remaining"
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
                    // A phase animator, not a `repeatForever` animation started in
                    // `onAppear`: the list's lazy stack keeps a removed banner's
                    // views, and that animation went on in them, redrawing the
                    // window on every frame. This one ends with the view.
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Palette.accent)
                        .frame(width: proxy.size.width * 0.25)
                        .phaseAnimator(Self.slidePhases) { segment, phase in
                            segment.offset(x: phase * proxy.size.width * 0.75)
                        } animation: { _ in
                            .easeInOut(duration: 1.2)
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
    /// The shortcut preset whose keys the hints show.
    var preset: KeymapPreset = .gmail

    /// The Next and Previous key caps: Gmail's `j` and `k`, else the arrows.
    private var stepKeys: (next: String, previous: String) {
        switch preset {
        case .gmail: return ("j", "k")
        case .appleMail, .outlook: return ("↓", "↑")
        }
    }

    /// Centred column, 10 apart.
    var body: some View {
        VStack(spacing: 10) {
            RimuMark(size: 40)
            Text("Your newest mail is ready")
                .font(Typography.title)
                .tracking(Typography.titleTracking)
                .foregroundStyle(Palette.textPrimary)
            Text("Older mail keeps downloading in the background. Try a search now, or start going through your inbox.")
                .font(Typography.body)
                .foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: Metrics.scaled(380))
            HStack(spacing: 14) {
                hint(MailCommand.focusSearch.keycap(in: preset), "search")
                hint(stepKeys.next, "next")
                hint(stepKeys.previous, "previous")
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
