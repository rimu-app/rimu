import AppKit

/// Pictures of windows for `DevSnapshot`: a window together with its child
/// windows (the recipient suggestions panel), each drawn where it sits, so
/// a picture shows a popover that reaches past its window's edge.
@MainActor
enum WindowPicture {
    /// The frame of a window and all its child windows together.
    ///
    /// - Parameter window: The window.
    /// - Returns: The union of the frames, in screen coordinates.
    static func frame(of window: NSWindow) -> CGRect {
        (window.childWindows ?? []).filter(\.isVisible).reduce(window.frame) { $0.union($1.frame) }
    }

    /// Draw a window and its visible child windows into one picture.
    ///
    /// - Parameter window: The window.
    /// - Returns: The picture at the window's scale, or `nil` when the window has no content.
    static func bitmap(of window: NSWindow) -> NSBitmapImageRep? {
        guard let own: NSBitmapImageRep = contentBitmap(of: window) else {
            return nil
        }
        let children: [NSWindow] = (window.childWindows ?? []).filter(\.isVisible)
        guard !children.isEmpty else {
            return own
        }
        let whole: CGRect = frame(of: window)
        let scale: CGFloat = CGFloat(own.pixelsWide) / max(window.frame.width, 1)
        guard
            let canvas: NSBitmapImageRep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(whole.width * scale), pixelsHigh: Int(whole.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)
        else {
            return own
        }
        // Points, not pixels: set before the context is made so it draws at the window's scale.
        canvas.size = whole.size
        guard let context: NSGraphicsContext = NSGraphicsContext(bitmapImageRep: canvas) else {
            return own
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        own.draw(in: window.frame.offsetBy(dx: -whole.minX, dy: -whole.minY))
        for child: NSWindow in children {
            contentBitmap(of: child)?.draw(
                in: child.frame.offsetBy(dx: -whole.minX, dy: -whole.minY), from: .zero, operation: .sourceOver,
                fraction: 1, respectFlipped: false, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        return canvas
    }

    /// Draw one window's own content (its frame view).
    ///
    /// - Parameter window: The window.
    /// - Returns: The picture, or `nil` when the window has no content.
    private static func contentBitmap(of window: NSWindow) -> NSBitmapImageRep? {
        guard let view: NSView = window.contentView?.superview ?? window.contentView,
            let bitmap: NSBitmapImageRep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else {
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }
}
