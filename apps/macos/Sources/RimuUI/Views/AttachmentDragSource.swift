import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A clear layer over an attachment chip that takes its mouse: a click runs
/// the chip's action, a drag carries the attachment out as a file.
struct AttachmentDragSource: NSViewRepresentable {
    /// The main window model.
    let model: AppModel
    /// The attachment a drag carries.
    let item: AttachmentDragItem
    /// What a click does.
    let onClick: @MainActor () -> Void

    /// Create the layer.
    ///
    /// - Parameter context: The representable context.
    /// - Returns: The view.
    func makeNSView(context: Context) -> AttachmentDragView {
        let view: AttachmentDragView = AttachmentDragView()
        updateNSView(view, context: context)
        return view
    }

    /// Hand the view the current attachment and action.
    ///
    /// - Parameters:
    ///   - nsView: The view.
    ///   - context: The representable context.
    func updateNSView(_ nsView: AttachmentDragView, context: Context) {
        nsView.model = model
        nsView.item = item
        nsView.onClick = onClick
    }
}

/// The AppKit view behind `AttachmentDragSource`.
final class AttachmentDragView: NSView, NSDraggingSource {
    /// How far the pointer moves before a press becomes a drag, in points.
    static let dragThreshold: CGFloat = 4
    /// The side of the dragged file icon, in points.
    static let iconSide: CGFloat = 32

    /// The main window model.
    weak var model: AppModel?
    /// The attachment a drag carries.
    var item: AttachmentDragItem?
    /// What a click does.
    var onClick: (@MainActor () -> Void)?
    /// Where the current press began, in window coordinates.
    private var pressLocation: NSPoint?
    /// Whether the current press became a drag.
    private var isDragging: Bool = false

    /// Whether a press became a drag.
    ///
    /// - Parameters:
    ///   - start: Where the press began.
    ///   - current: Where the pointer is.
    /// - Returns: `true` beyond `dragThreshold`.
    static func isDrag(from start: NSPoint, to current: NSPoint) -> Bool {
        hypot(current.x - start.x, current.y - start.y) > dragThreshold
    }

    /// A drag can start from a window that is not in front, as in Finder.
    ///
    /// - Parameter event: The first click.
    /// - Returns: `true`.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// Remember where the press began.
    ///
    /// - Parameter event: The mouse-down.
    override func mouseDown(with event: NSEvent) {
        pressLocation = event.locationInWindow
        isDragging = false
    }

    /// Start the drag once the pointer has moved far enough.
    ///
    /// - Parameter event: The mouse-dragged.
    override func mouseDragged(with event: NSEvent) {
        guard !isDragging, let pressLocation, Self.isDrag(from: pressLocation, to: event.locationInWindow) else {
            return
        }
        guard let model, let item else {
            return
        }
        isDragging = true
        let provider: AttachmentPromiseProvider = AttachmentPromiseProvider.make(model: model, item: item)
        Task { await provider.stageFile() }
        let dragged: NSDraggingItem = NSDraggingItem(pasteboardWriter: provider)
        let type: UTType = UTType(item.typeIdentifier) ?? .data
        let point: NSPoint = convert(event.locationInWindow, from: nil)
        let frame: NSRect = NSRect(
            x: point.x - Self.iconSide / 2, y: point.y - Self.iconSide / 2, width: Self.iconSide, height: Self.iconSide)
        dragged.setDraggingFrame(frame, contents: NSWorkspace.shared.icon(for: type))
        beginDraggingSession(with: [dragged], event: event, source: self)
    }

    /// A press released in place is a click.
    ///
    /// - Parameter event: The mouse-up.
    override func mouseUp(with event: NSEvent) {
        defer { pressLocation = nil }
        guard !isDragging, pressLocation != nil, bounds.contains(convert(event.locationInWindow, from: nil)) else {
            return
        }
        onClick?()
    }

    // MARK: NSDraggingSource

    /// Attachments are copied, never moved or linked.
    ///
    /// - Parameters:
    ///   - session: The drag.
    ///   - context: Inside or outside the app.
    /// - Returns: `.copy`.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    /// Forget the press when the drag ends.
    ///
    /// - Parameters:
    ///   - session: The drag.
    ///   - screenPoint: Where it ended.
    ///   - operation: What the receiver did.
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
        pressLocation = nil
    }
}
