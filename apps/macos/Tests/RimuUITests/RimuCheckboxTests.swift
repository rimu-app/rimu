import AppKit
import SwiftUI
import XCTest

@testable import RimuUI

/// The checkbox's colours, its mark and what assistive apps see.
@MainActor
final class RimuCheckboxTests: XCTestCase {
    /// A checked box is filled with accent/default and marked with
    /// toggle/knob-on; an empty one has neither.
    func testFillAndMarkOnlyWhenOn() {
        XCTAssertEqual(CheckboxLook.fill(isOn: true), .accent)
        XCTAssertEqual(PaletteColor.accent.token, .accentDefault)
        XCTAssertEqual(CheckboxLook.mark(isOn: true), .toggleKnobOn)
        XCTAssertNil(CheckboxLook.fill(isOn: false))
        XCTAssertNil(CheckboxLook.mark(isOn: false))
    }

    /// An empty box has a 1.5 pt border/control outline, a checked one none.
    func testOutline() {
        XCTAssertEqual(
            CheckboxLook.outline(isOn: false, increasedContrast: false),
            CheckboxLook.Outline(color: .borderControl, width: 1.5))
        XCTAssertNil(CheckboxLook.outline(isOn: true, increasedContrast: false))
    }

    /// With Increase Contrast both states are outlined in text/primary.
    func testOutlineWithIncreaseContrast() {
        XCTAssertEqual(
            CheckboxLook.outline(isOn: false, increasedContrast: true),
            CheckboxLook.Outline(color: .textPrimary, width: 1.5))
        XCTAssertEqual(
            CheckboxLook.outline(isOn: true, increasedContrast: true),
            CheckboxLook.Outline(color: .textPrimary, width: 1))
    }

    /// The mark is the Figma one in a 16 pt box and scales with the box.
    func testCheckMarkGeometry() {
        let small: CGRect = CheckMark().path(in: CGRect(x: 0, y: 0, width: 16, height: 16)).boundingRect
        XCTAssertEqual(small.minX, 4.2, accuracy: 0.001)
        XCTAssertEqual(small.minY, 5.2, accuracy: 0.001)
        XCTAssertEqual(small.width, 7.6, accuracy: 0.001)
        XCTAssertEqual(small.height, 5.8, accuracy: 0.001)
        let large: CGRect = CheckMark().path(in: CGRect(x: 10, y: 10, width: 32, height: 32)).boundingRect
        XCTAssertEqual(large.minX, 18.4, accuracy: 0.001)
        XCTAssertEqual(large.width, 15.2, accuracy: 0.001)
    }

    /// The box is 16 pt with an 18 pt title line; captions start 24 in.
    func testMetrics() {
        XCTAssertEqual(CheckboxLook.side, 16)
        XCTAssertEqual(CheckboxLook.lineHeight, 18)
        XCTAssertEqual(TextScale.scaled(CheckboxLook.side, by: 1) + 8, 24)
    }

    /// A hosted checkbox is one checkbox element with its label and value,
    /// and pressing it changes the value.
    func testHostedCheckboxIsACheckboxWithItsValue() throws {
        let value: ValueBox = ValueBox()
        let binding: Binding<Bool> = Binding(get: { value.isOn }, set: { value.isOn = $0 })
        _ = NSApplication.shared
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 60), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let view: NSHostingView<RimuCheckbox<CheckboxTitle>> = NSHostingView(
            rootView: RimuCheckbox("Show mail in Spotlight", isOn: binding))
        window.contentView = view
        window.orderFrontRegardless()
        defer { window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        let elements: [NSObject] = Self.descendants(of: view)
        try XCTSkipIf(elements.isEmpty, "the hosting view exposes no accessibility tree here")
        let boxes: [NSAccessibilityProtocol] = elements.compactMap { $0 as? NSAccessibilityProtocol }
            .filter { $0.accessibilityRole() == .checkBox }
        XCTAssertEqual(boxes.count, 1, "one checkbox, the label is part of it")
        let box: NSAccessibilityProtocol = try XCTUnwrap(boxes.first)
        XCTAssertEqual(box.accessibilityLabel() ?? box.accessibilityTitle(), "Show mail in Spotlight")
        XCTAssertEqual((box.accessibilityValue() as? NSNumber)?.boolValue, true)

        XCTAssertTrue(box.accessibilityPerformPress())
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertFalse(value.isOn)
        let after: [NSAccessibilityProtocol] = Self.descendants(of: view).compactMap { $0 as? NSAccessibilityProtocol }
            .filter { $0.accessibilityRole() == .checkBox }
        XCTAssertEqual((after.first?.accessibilityValue() as? NSNumber)?.boolValue, false)
    }

    // MARK: Clicks

    /// A 300 × 60 window with one checkbox, "Group by day", 20 from the
    /// left and the top.
    ///
    /// - Parameters:
    ///   - value: The value the checkbox reads and writes.
    ///   - enabled: Whether the checkbox is enabled.
    /// - Returns: The window, ordered in far outside every display.
    private func makeWindow(_ value: ValueBox, enabled: Bool = true) -> NSWindow {
        let binding: Binding<Bool> = Binding(get: { value.isOn }, set: { value.isOn = $0 })
        let view: some View = RimuCheckbox("Group by day", isOn: binding)
            .disabled(!enabled)
            .padding(20)
            .frame(width: 300, height: 60, alignment: .topLeading)
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 300, height: 60), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.layoutIfNeeded()
        window.displayIfNeeded()
        // SwiftUI takes clicks only in a window that is on screen; this one is far outside every display.
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        return window
    }

    /// Click a point of the window.
    ///
    /// - Parameters:
    ///   - x: Points from the left edge.
    ///   - y: Points from the top edge.
    ///   - window: The window.
    private func click(x: CGFloat, y: CGFloat, in window: NSWindow) {
        let location: CGPoint = CGPoint(x: x, y: 60 - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event: NSEvent = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0)
            else {
                XCTFail("no event")
                return
            }
            window.sendEvent(event)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    /// A click on the box changes the value, and a second one changes it back.
    func testAClickOnTheBoxChangesTheValue() {
        let value: ValueBox = ValueBox()
        let window: NSWindow = makeWindow(value)
        defer { window.close() }
        click(x: 28, y: 29, in: window)
        XCTAssertFalse(value.isOn)
        click(x: 28, y: 29, in: window)
        XCTAssertTrue(value.isOn)
    }

    /// A click on the title changes the value too; one beside the title does not.
    func testAClickOnTheTitleChangesTheValue() {
        let value: ValueBox = ValueBox()
        let window: NSWindow = makeWindow(value)
        defer { window.close() }
        click(x: 70, y: 29, in: window)
        XCTAssertFalse(value.isOn)
        click(x: 260, y: 29, in: window)
        XCTAssertFalse(value.isOn, "the pane beside the title is not the checkbox")
    }

    /// A disabled checkbox takes no click.
    func testADisabledCheckboxTakesNoClick() {
        let value: ValueBox = ValueBox()
        let window: NSWindow = makeWindow(value, enabled: false)
        defer { window.close() }
        click(x: 28, y: 29, in: window)
        XCTAssertTrue(value.isOn)
    }

    /// Every accessibility element under an element, depth first.
    ///
    /// - Parameter element: The root.
    /// - Returns: The elements below it.
    private static func descendants(of element: NSObject) -> [NSObject] {
        let children: [NSObject] = ((element as? NSAccessibilityProtocol)?.accessibilityChildren() ?? [])
            .compactMap { $0 as? NSObject }
        return children + children.flatMap { descendants(of: $0) }
    }
}

/// A value a hosted checkbox reads and writes.
@Observable
private final class ValueBox {
    /// The value; starts checked.
    var isOn: Bool = true
}
