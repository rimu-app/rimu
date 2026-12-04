import SwiftUI

/// The kinds of the Figma "Status banner" (States board, card "Banners").
public enum BannerKind: Equatable, Sendable {
    /// Information (notifications off in System Settings).
    case info
    /// Something failed (a removal or a save).
    case danger
}

/// What a banner says: its kind, title, detail and action label.
public struct BannerContent: Equatable, Sendable {
    /// The kind.
    public let kind: BannerKind
    /// The title (Body Medium).
    public let title: String
    /// The detail (Caption).
    public let detail: String
    /// The action label (12 Semibold).
    public let action: String
}

/// The colours and icon of a banner kind: Info is bg/inset with icon/bell
/// (lines text/secondary), a text/primary title and a text/accent action;
/// Danger is status/danger-soft with icon/alert, title, icon lines and
/// action in status/danger. The detail is text/secondary in both.
struct BannerStyle: Equatable {
    /// The fill.
    let fill: Color
    /// The icon.
    let icon: Icon
    /// The icon's line colour.
    let iconColor: Color
    /// The title colour.
    let title: Color
    /// The action colour.
    let action: Color

    /// The style of a kind.
    ///
    /// - Parameter kind: The kind.
    init(kind: BannerKind) {
        switch kind {
        case .info:
            fill = Palette.inset
            icon = .bell
            iconColor = Palette.textSecondary
            title = Palette.textPrimary
            action = Palette.textAccent
        case .danger:
            fill = Palette.dangerSoft
            icon = .alert
            iconColor = Palette.danger
            title = Palette.danger
            action = Palette.danger
        }
    }
}
