import SwiftUI

/// The Figma "Sync banner" above the list during an account's first sync:
/// radius 8, bg/surface, border/subtle, padding 10/12/12/12, 8 apart. The
/// bridge reports no progress counts, so the bar is indeterminate.
struct FirstSyncBanner: View {
    /// The account's name.
    let accountName: String
    /// Animation phase of the indeterminate bar.
    @State private var phase: CGFloat = 0

    /// Title line, bar and note.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                IconView(.refresh, size: 14)
                Text("Downloading \(accountName), newest first")
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2).fill(Palette.inset)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Palette.accent)
                        .frame(width: proxy.size.width * 0.25)
                        .offset(x: phase * proxy.size.width * 0.75)
                }
            }
            .frame(height: 4)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                    phase = 1
                }
            }
            Text("Search already covers everything downloaded so far.")
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textSecondary)
        }
        .padding(.top, 10)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .accessibilityElement(children: .combine)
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
