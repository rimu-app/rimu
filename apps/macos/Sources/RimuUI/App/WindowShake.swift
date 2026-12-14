import AppKit
import QuartzCore

/// Shakes a window once sideways, the way the Mac refuses a wrong password:
/// three swings of `amplitude` points each way over `duration`, ending
/// exactly where the window was. Used when the missing attachment warning
/// holds a Send back in a compose window (Zen too).
@MainActor
enum WindowShake {
    /// How long the shake lasts, in seconds.
    static let duration: TimeInterval = 0.4
    /// How many times the window swings left and right.
    static let swings: Int = 3
    /// How far each swing goes, in points.
    static let amplitude: CGFloat = 9
    /// Windows shaking now; a second shake waits for the first to end, so
    /// it never starts from a swung position.
    private static var shaking: Set<ObjectIdentifier> = []

    /// The sideways offsets the window passes through, in order: from where
    /// it is, `swings` times left then right, and back.
    ///
    /// - Parameters:
    ///   - swings: How many left-and-right swings.
    ///   - amplitude: How far each goes.
    /// - Returns: The offsets, starting and ending at 0.
    static func offsets(swings: Int, amplitude: CGFloat) -> [CGFloat] {
        var offsets: [CGFloat] = [0]
        for _ in 0..<max(0, swings) {
            offsets.append(-amplitude)
            offsets.append(amplitude)
        }
        offsets.append(0)
        return offsets
    }

    /// Shake a window once; the window ends at the frame it had.
    ///
    /// - Parameter window: The window.
    static func shake(_ window: NSWindow) {
        let id: ObjectIdentifier = ObjectIdentifier(window)
        guard !shaking.contains(id) else {
            return
        }
        shaking.insert(id)
        let origin: NSPoint = window.frame.origin
        let path: CGMutablePath = CGMutablePath()
        path.move(to: origin)
        for offset: CGFloat in offsets(swings: swings, amplitude: amplitude).dropFirst() {
            path.addLine(to: CGPoint(x: origin.x + offset, y: origin.y))
        }
        let animation: CAKeyframeAnimation = CAKeyframeAnimation()
        animation.path = path
        animation.duration = duration
        animation.calculationMode = .linear
        window.animations = ["frameOrigin": animation]
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            window.animator().setFrameOrigin(origin)
        } completionHandler: {
            MainActor.assumeIsolated {
                window.setFrameOrigin(origin)
                shaking.remove(id)
            }
        }
    }
}
