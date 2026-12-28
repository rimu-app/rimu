import AppKit
import RimuCore
import SwiftUI
import XCTest

@testable import RimuUI

/// The text typed in an address field stands on the line of the recipients
/// before it, which are higher than the input.
@MainActor
final class RecipientFieldLineTests: XCTestCase {
    /// An address field over a draft.
    private struct Host: View {
        /// The draft.
        let model: ComposeModel
        /// Which field.
        let field: AddressField
        /// The field with the keyboard.
        @FocusState private var focus: ComposeFieldFocus?

        /// The field.
        var body: some View {
            RecipientField(model: model, field: field, label: "", focus: $focus)
        }
    }

    /// Where the input is in an address field with "ann@example.org" and "mich" typed after it.
    ///
    /// - Parameters:
    ///   - field: Which field.
    ///   - others: Recipients before "ann@example.org".
    ///   - width: The field's width.
    /// - Returns: The field's height and the input's frame, from the field's top.
    private func input(
        in field: AddressField, after others: [String] = [], width: CGFloat
    ) throws -> (height: CGFloat, frame: CGRect) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        let model: ComposeModel = ComposeModel(
            draft: ComposeDraft(accountID: 1), accounts: try service.accounts(), initialFocus: .to, service: service)
        for address in others + ["ann@example.org"] {
            model.setTyping("\(address),", in: field)
        }
        model.setTyping("mich", in: field)

        let host: NSView = NSHostingView(rootView: Host(model: model, field: field).frame(width: width))
        host.frame = CGRect(origin: .zero, size: CGSize(width: width, height: host.fittingSize.height))
        host.layoutSubtreeIfNeeded()
        let input: NSTextField = try XCTUnwrap(Self.textField(in: host))
        let frame: CGRect = input.convert(input.bounds, to: host)
        return (host.bounds.height, host.isFlipped ? frame : CGRect(
            x: frame.minX, y: host.bounds.height - frame.maxY, width: frame.width, height: frame.height))
    }

    /// The editable text field in a view.
    ///
    /// - Parameter view: The view.
    /// - Returns: The first one; `nil` without any.
    private static func textField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable {
            return field
        }
        return view.subviews.lazy.compactMap(textField(in:)).first
    }

    /// Beside a recipient the input is in the middle of the line, as the recipient's name is.
    func testTypedTextIsOnTheLineOfTheRecipients() throws {
        for field in AddressField.allCases {
            let (height, frame) = try input(in: field, width: 500)
            XCTAssertEqual(frame.midY, height / 2, accuracy: 0.51, "\(field)")
        }
    }

    /// So it is on a second line, whose recipients are 22 high.
    func testTypedTextIsOnTheLineOfTheRecipientsAfterAWrap() throws {
        let (height, frame) = try input(in: .to, after: ["bob.longname@example.org"], width: 300)
        XCTAssertGreaterThan(height, 44, "the recipients take two lines")
        XCTAssertGreaterThan(frame.minX, 100, "the input is beside a recipient")
        XCTAssertEqual(frame.midY, height - 11, accuracy: 0.51)
    }

    /// Only the input takes what is left of its line.
    func testTheInputFillsItsLine() throws {
        let (_, frame) = try input(in: .to, width: 500)
        XCTAssertEqual(frame.maxX, 500, accuracy: 3)
    }
}
