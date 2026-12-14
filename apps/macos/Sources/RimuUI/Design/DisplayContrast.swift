import AppKit
import Observation

/// Whether the Mac's Increase Contrast setting (System Settings ›
/// Accessibility › Display) is on, app-wide.
///
/// It works as `ActiveTheme` does for colours: `Palette` reads `isIncreased`,
/// an `@Observable` property, on every colour lookup, so each SwiftUI body
/// that draws a Palette colour repaints when the setting changes, with no
/// view identity or state reset. With it on, faint text takes the medium
/// colour and medium text the main one (`resolved`), and rows, buttons and
/// switches draw outlines (`RowLook`, `RimuButton`, `RimuToggle`).
///
/// `shared` starts off and follows the system only after `followSystem()`
/// (called at launch), so unit tests never depend on the Mac's setting;
/// tests pass the flag to the pure functions instead. A snapshot run can pin
/// it on with `RIMU_SNAPSHOT_INCREASE_CONTRAST=1`.
@Observable
public final class DisplayContrast: @unchecked Sendable {
    /// The app's instance. Changed on the main thread only.
    public static let shared: DisplayContrast = DisplayContrast()

    /// Whether Increase Contrast is on (observed).
    public private(set) var isIncreased: Bool
    /// Whether a snapshot run pinned the value, so system changes are ignored.
    @ObservationIgnored private var isPinned: Bool = false
    /// The workspace observer, once following the system.
    @ObservationIgnored private var observer: NSObjectProtocol?

    /// Start with a value.
    ///
    /// - Parameter isIncreased: Whether Increase Contrast is on at first.
    init(isIncreased: Bool = false) {
        self.isIncreased = isIncreased
    }

    /// Read the system setting now and again whenever the display options
    /// change (`NSWorkspace.accessibilityDisplayOptionsDidChangeNotification`).
    /// Calling it again does nothing more.
    @MainActor
    public func followSystem() {
        apply(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
        guard observer == nil else {
            return
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.apply(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
            }
        }
    }

    /// Set the value, unless a snapshot run pinned it; does nothing when unchanged.
    ///
    /// - Parameter increased: Whether Increase Contrast is on.
    @MainActor
    public func apply(_ increased: Bool) {
        guard !isPinned, increased != isIncreased else {
            return
        }
        isIncreased = increased
    }

    /// Set the value and ignore the system from now on (snapshot runs).
    ///
    /// - Parameter increased: Whether Increase Contrast is on.
    @MainActor
    public func pin(_ increased: Bool) {
        isPinned = false
        apply(increased)
        isPinned = true
    }

    /// The Palette colour a view draws with in place of the one it asks for:
    /// with Increase Contrast on, text/tertiary becomes text/secondary and
    /// text/secondary becomes text/primary (one step each, never chained);
    /// every other colour, and every colour with it off, stays.
    ///
    /// - Parameters:
    ///   - color: The colour asked for.
    ///   - increased: Whether Increase Contrast is on.
    /// - Returns: The colour to draw with.
    static func resolved(_ color: PaletteColor, increased: Bool) -> PaletteColor {
        guard increased else {
            return color
        }
        switch color {
        case .textTertiary:
            return .textSecondary
        case .textSecondary:
            return .textPrimary
        default:
            // Deliberate fallback: only the two text levels move; the other
            // tokens (an open, growing set) keep their own colour.
            return color
        }
    }
}
