import AppKit
import Observation
import SwiftUI

/// The text size every `Typography` font and every `Metrics.scaled` value
/// resolves from, app-wide (Settings › Appearance › Text size).
///
/// It works as `ActiveTheme` does for colours: `Typography`'s fonts and
/// `Metrics.scaled` are computed on each read from `size` here, an
/// `@Observable` property, so every SwiftUI body that uses one (in any
/// window: main, Settings, compose, message windows, onboarding, popovers)
/// is recorded as depending on it and is re-evaluated when `apply` changes
/// it, with no view identity or state reset. AppKit-drawn text (the compose
/// editor, the date fields) listens for `didChangeNotification`. Email
/// bodies never read it.
@Observable
public final class TextScale: @unchecked Sendable {
    /// The app's instance. Changed on the main thread only.
    public static let shared: TextScale = TextScale()

    /// Posted on the main thread after the text size changed.
    public static let didChangeNotification: Notification.Name = Notification.Name("RimuTextScaleDidChange")

    /// The active text size.
    public private(set) var size: TextSize

    /// Start at Default.
    ///
    /// - Parameter size: The first size.
    init(size: TextSize = .default) {
        self.size = size
    }

    /// The active factor (observed).
    public var factor: CGFloat {
        size.scale
    }

    /// Make a text size the active one; does nothing when it already is.
    ///
    /// - Parameter newSize: The size.
    @MainActor
    public func apply(_ newSize: TextSize) {
        guard newSize != size else { return }
        size = newSize
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// A length at a factor, rounded to half a point; the length itself,
    /// bit for bit, at 1 (so Default draws exactly as before).
    ///
    /// - Parameters:
    ///   - value: The length at Default.
    ///   - factor: The factor.
    /// - Returns: The scaled length.
    public static func scaled(_ value: CGFloat, by factor: CGFloat) -> CGFloat {
        if factor == 1 {
            return value
        }
        return (value * factor * 2).rounded() / 2
    }
}

/// Fixed lengths that hold text (line heights, row heights, menu widths),
/// scaled with the text size so scaled text never clips.
public enum Metrics {
    /// A length at the active text size (observed by the body that reads it).
    ///
    /// - Parameter value: The length at Default.
    /// - Returns: The length, rounded to half a point; `value` itself at Default.
    public static func scaled(_ value: CGFloat) -> CGFloat {
        TextScale.scaled(value, by: TextScale.shared.factor)
    }

    /// The active factor, for layout calculators that take it as an input.
    public static var factor: CGFloat {
        TextScale.shared.factor
    }
}
