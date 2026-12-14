import CoreGraphics
import Foundation

/// The Appearance "Text size" control: how large the app's own text is.
///
/// It scales the text of the list, the reader's chrome, compose, menus,
/// popovers, the sidebar, the tab bar, toasts and Settings, and the heights
/// that hold that text. Email bodies keep their own size (Settings ›
/// Reading). Default is the app's designed size; Large is 15 % bigger (the
/// Figma frame); Small and Larger are one step either side: Small takes 13 pt
/// body text to 12 and keeps 11 pt captions at 10, the smallest that stays
/// legible, and Larger takes 13 pt to 17, twice the Large step.
public enum TextSize: String, CaseIterable, Sendable {
    /// 8 % smaller.
    case small
    /// The designed sizes.
    case `default`
    /// 15 % bigger.
    case large
    /// 30 % bigger.
    case larger

    /// The factor every font size and text-holding metric is multiplied by.
    public var scale: CGFloat {
        switch self {
        case .small: return 0.92
        case .default: return 1
        case .large: return 1.15
        case .larger: return 1.30
        }
    }

    /// The segment label.
    public var title: String {
        switch self {
        case .small: return "Small"
        case .default: return "Default"
        case .large: return "Large"
        case .larger: return "Larger"
        }
    }
}
