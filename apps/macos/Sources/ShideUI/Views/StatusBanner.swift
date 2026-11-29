import SwiftUI

/// The Figma "Status banner" (States board, card "Banners"): padding
/// 9/10/9/12, 10 apart, top-aligned, radius 8; a 16 pt icon, the title (Body
/// Medium) over the detail (Caption, text/secondary) 2 apart and filling,
/// then the action (12 Semibold). Colours and icon come from its kind.
struct StatusBanner: View {
    /// What it says.
    let content: BannerContent
    /// What the action does.
    let action: () -> Void

    /// The banner.
    var body: some View {
        let style: BannerStyle = BannerStyle(kind: content.kind)
        HStack(alignment: .top, spacing: 10) {
            IconView(style.icon, color: style.iconColor)
                .frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(content.title)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(style.title)
                    .frame(height: 18)
                Text(content.detail)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textSecondary)
                    .frame(height: 14)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: action) {
                Text(content.action)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(style.action)
                    .frame(height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 9)
        .padding(.trailing, 10)
        .padding(.bottom, 9)
        .padding(.leading, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
