import AppKit
import SwiftUI

/// The app's own motion, with the system's "Reduce motion" setting applied:
/// with it on, a change happens at once and a view appears by fading, never
/// by moving. With it off, the base animation or transition is used as is.
enum Motion {
    /// The animation to use.
    ///
    /// - Parameters:
    ///   - base: The animation wanted when motion is allowed.
    ///   - reduce: Whether Reduce Motion is on.
    /// - Returns: `base`, or `nil` (no animation) when `reduce` is set.
    static func animation(_ base: Animation, reduce: Bool) -> Animation? {
        reduce ? nil : base
    }

    /// The transition to use.
    ///
    /// - Parameters:
    ///   - base: The transition wanted when motion is allowed.
    ///   - reduce: Whether Reduce Motion is on.
    /// - Returns: `base`, or an opacity-only transition when `reduce` is set.
    static func transition(_ base: AnyTransition, reduce: Bool) -> AnyTransition {
        reduce ? .opacity : base
    }

    /// Whether Reduce Motion is on, for code outside a view (a view reads
    /// `@Environment(\.accessibilityReduceMotion)`).
    ///
    /// - Returns: The system's setting now.
    @MainActor
    static var systemReduces: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}
