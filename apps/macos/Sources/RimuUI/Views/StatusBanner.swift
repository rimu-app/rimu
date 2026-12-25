import SwiftUI

/// The Figma "Status banner" (States board, card "Banners"): padding
/// 9/10/9/12, 10 apart, top-aligned, radius 8; a 16 pt icon, the title (Body
/// Medium) over the detail (Caption, text/secondary) 2 apart and filling,
/// then the action (12 Semibold; none when the content has no action text).
/// Both texts take one line; a longer detail, such as a list of files, is cut
/// and shows whole as the detail's tooltip.
/// Colours and icon come from its kind; a banner may name its own icon.
struct StatusBanner: View {
    /// What it says.
    let content: BannerContent
    /// The icon instead of the kind's (the Outbox's offline banner uses icon/cloud-off).
    var icon: Icon?
    /// What the action does.
    var action: () -> Void = {}

    /// The banner.
    var body: some View {
        let style: BannerStyle = BannerStyle(kind: content.kind)
        HStack(alignment: .top, spacing: 10) {
            IconView(icon ?? style.icon, color: style.iconColor)
                .frame(width: Metrics.scaled(16), height: Metrics.scaled(16))
            VStack(alignment: .leading, spacing: 2) {
                Text(content.title)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(style.title)
                    .frame(height: Metrics.scaled(18))
                Text(content.detail)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textSecondary)
                    .frame(height: Metrics.scaled(14))
                    .help(content.detail)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !content.action.isEmpty {
                Button(action: action) {
                    Text(content.action)
                        .font(.system(size: Typography.size(12), weight: .semibold))
                        .foregroundStyle(style.action)
                        .frame(height: Metrics.scaled(16))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 9)
        .padding(.trailing, 10)
        .padding(.bottom, 9)
        .padding(.leading, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
