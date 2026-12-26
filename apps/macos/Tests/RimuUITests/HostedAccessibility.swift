import AppKit
import XCTest

/// The accessibility tree of a hosted SwiftUI view, as VoiceOver finds it.
///
/// SwiftUI builds the tree only once something asks for it the way an
/// assistive app does: by setting `AXEnhancedUserInterface` on the
/// application. `open(_:)` sets it on this test process alone, through
/// AppKit's own method; no system setting changes and no permission is needed.
@MainActor
enum HostedAccessibility {
    /// Show a view in a window with its accessibility tree built. The tree
    /// is no longer asked for once the test has ended.
    ///
    /// - Parameters:
    ///   - view: The hosting view.
    ///   - size: The window's content size.
    ///   - test: The test, which closes the window when it ends.
    /// - Returns: The elements under the view, depth first.
    /// - Throws: When the tree is still empty after two seconds.
    static func open(_ view: NSView, size: CGSize, in test: XCTestCase) async throws -> [NSObject] {
        setEnhanced(true)
        let window: NSWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        test.addTeardownBlock { @MainActor in
            window.close()
            setEnhanced(false)
        }
        window.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()
        for _ in 0..<40 where elements(under: view).isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        let elements: [NSObject] = elements(under: view)
        return try XCTUnwrap(elements.isEmpty ? nil : elements, "the hosting view exposes no accessibility tree")
    }

    /// Every accessibility element under an element.
    ///
    /// - Parameter element: The root.
    /// - Returns: The elements, depth first.
    static func elements(under element: NSObject) -> [NSObject] {
        let children: [NSObject] = ((element as AnyObject).accessibilityChildren?() ?? []).compactMap { $0 as? NSObject }
        return children + children.flatMap { elements(under: $0) }
    }

    /// Say to this process's application whether an assistive app reads it.
    ///
    /// - Parameter isOn: Whether one does.
    private static func setEnhanced(_ isOn: Bool) {
        // The attribute has no property in the current protocol, only this older setter.
        let setter: Selector = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApplication.shared.perform(setter, with: NSNumber(value: isOn), with: "AXEnhancedUserInterface")
    }
}

/// What an assistive app reads from an element. SwiftUI's elements answer
/// the accessibility messages without declaring `NSAccessibilityProtocol`, so
/// a cast to it finds nothing: the messages are sent to the object itself.
@MainActor
extension NSObject {
    /// Its label, else its title.
    var spokenLabel: String? {
        let object: AnyObject = self
        return object.accessibilityLabel?() ?? object.accessibilityTitle?()
    }

    /// Its role.
    var spokenRole: NSAccessibility.Role? {
        (self as AnyObject).accessibilityRole?() ?? nil
    }

    /// Its value.
    var spokenValue: Any? {
        (self as AnyObject).accessibilityValue?() ?? nil
    }

    /// Whether it is read as selected.
    var isSpokenSelected: Bool {
        (self as AnyObject).isAccessibilitySelected?() ?? false
    }

    /// The names of its actions, in order.
    var spokenActions: [String] {
        ((self as AnyObject).accessibilityCustomActions?() ?? []).map(\.name)
    }

    /// Press it.
    ///
    /// - Returns: Whether it took the press.
    func press() -> Bool {
        (self as AnyObject).accessibilityPerformPress?() ?? false
    }
}
