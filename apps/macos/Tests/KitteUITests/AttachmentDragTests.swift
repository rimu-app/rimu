import AppKit
import Foundation
import KitteCore
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import KitteUI

/// Dragging an attachment out of the window: the dropped file's name, type and
/// contents, and the file other apps read when they do not take promises.
@MainActor
final class AttachmentDragTests: XCTestCase {
    /// A scratch directory removed after each test.
    private var base: URL = FileManager.default.temporaryDirectory

    /// Create the scratch directory.
    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("kitte-drag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    /// Remove the scratch directory.
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: base)
    }

    /// A model over a fake with a PDF, an app and a nameless image on message 1.
    ///
    /// - Returns: The fake and the model.
    private func makeModel() -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        service.setAttachments(
            [
                AttachmentFile(filename: "Q3 report.pdf", mime: "application/pdf", data: Data("%PDF".utf8)),
                AttachmentFile(filename: "Setup.app", mime: "application/octet-stream", data: Data("x".utf8)),
                AttachmentFile(filename: "", mime: "image/png", data: Data("png".utf8)),
            ],
            for: 1
        )
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in nil }),
            attachmentSession: AttachmentSession(base: base),
            openFile: { _ in }
        )
        return (service, model)
    }

    /// The dropped file keeps the attachment's name, made safe; the type follows the extension, then the MIME type.
    func testDragItemNameAndType() {
        let pdf: AttachmentDragItem = AttachmentDragItem(source: .message(1), index: 0, filename: "Q3 report.pdf", mime: "application/pdf")
        XCTAssertEqual(pdf.fileName, "Q3 report.pdf")
        XCTAssertEqual(pdf.typeIdentifier, UTType.pdf.identifier)

        let hostile: AttachmentDragItem = AttachmentDragItem(source: .message(1), index: 0, filename: "../a/b.txt", mime: "")
        XCTAssertEqual(hostile.fileName, "_a_b.txt")
        XCTAssertEqual(hostile.typeIdentifier, UTType.plainText.identifier)

        let nameless: AttachmentDragItem = AttachmentDragItem(source: .outgoing(7), index: 2, filename: "", mime: "image/png")
        XCTAssertEqual(nameless.fileName, "Untitled")
        XCTAssertEqual(nameless.typeIdentifier, UTType.png.identifier)

        let unknown: AttachmentDragItem = AttachmentDragItem(source: .message(1), index: 0, filename: "blob", mime: "")
        XCTAssertEqual(unknown.typeIdentifier, UTType.data.identifier)
    }

    /// Saving reports whether the file was written, and says so when it was not.
    func testSaveReportsSuccess() async throws {
        let (service, model) = makeModel()
        let destination: URL = base.appendingPathComponent("out.pdf")
        let saved: Bool = await model.saveAttachment(from: .message(1), index: 0, to: destination)
        XCTAssertTrue(saved)
        XCTAssertEqual(try Data(contentsOf: destination), Data("%PDF".utf8))

        let missing: Bool = await model.saveAttachment(from: .message(1), index: 9, to: base.appendingPathComponent("none"))
        XCTAssertFalse(missing)
        XCTAssertNotNil(model.notice)
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// A promise names the file and writes the attachment where the receiver asks, any type included.
    func testPromiseWritesTheFile() async throws {
        let (service, model) = makeModel()
        for (index, expected) in [(0, "Q3 report.pdf"), (1, "Setup.app"), (2, "Untitled")] {
            let provider: AttachmentPromiseProvider = AttachmentPromiseProvider.make(
                model: model, item: AttachmentDragItem(source: .message(1), index: index, filename: index == 2 ? "" : expected, mime: ""))
            XCTAssertEqual(provider.filePromiseProvider(provider, fileNameForType: provider.fileType), expected)
            let destination: URL = base.appendingPathComponent(expected)
            let failure: Error? = await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
                provider.filePromiseProvider(provider, writePromiseTo: destination) { error in
                    continuation.resume(returning: error)
                }
            }
            XCTAssertNil(failure)
            XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path), expected)
        }
        XCTAssertEqual(try Data(contentsOf: base.appendingPathComponent("Q3 report.pdf")), Data("%PDF".utf8))
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// A promise for an attachment that is gone fails and leaves a notice.
    func testPromiseFailureIsReported() async {
        let (_, model) = makeModel()
        let provider: AttachmentPromiseProvider = AttachmentPromiseProvider.make(
            model: model, item: AttachmentDragItem(source: .message(1), index: 9, filename: "gone.pdf", mime: ""))
        let failure: Error? = await withCheckedContinuation { (continuation: CheckedContinuation<Error?, Never>) in
            provider.filePromiseProvider(provider, writePromiseTo: base.appendingPathComponent("gone.pdf")) { error in
                continuation.resume(returning: error)
            }
        }
        XCTAssertNotNil(failure)
        XCTAssertNotNil(model.notice)
    }

    /// Apps that only read file URLs get a copy in the session directory, once it is ready.
    func testFileURLForOtherApps() async throws {
        let (service, model) = makeModel()
        let provider: AttachmentPromiseProvider = AttachmentPromiseProvider.make(
            model: model, item: AttachmentDragItem(source: .message(1), index: 0, filename: "Q3 report.pdf", mime: "application/pdf"))
        let pasteboard: NSPasteboard = NSPasteboard(name: NSPasteboard.Name("kitte-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(provider.writableTypes(for: pasteboard).contains(.fileURL))
        XCTAssertTrue(provider.writingOptions(forType: .fileURL, pasteboard: pasteboard).contains(.promised))
        XCTAssertNil(provider.pasteboardPropertyList(forType: .fileURL), "nothing is written before a drag starts")

        await provider.stageFile()
        let staged: URL = try XCTUnwrap(provider.stagedFile)
        XCTAssertEqual(staged.lastPathComponent, "Q3 report.pdf")
        XCTAssertTrue(AttachmentSession.isInside(staged, model.attachmentSession.directory))
        XCTAssertEqual(try Data(contentsOf: staged), Data("%PDF".utf8))
        let list: String = try XCTUnwrap(provider.pasteboardPropertyList(forType: .fileURL) as? String)
        XCTAssertEqual(URL(string: list)?.standardizedFileURL.path, staged.standardizedFileURL.path)
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// The pasteboard of a drag carries a promise of the attachment's type, which is what Finder reads.
    /// (AppKit lets a promise be received only during a real drop, so the name and the
    /// writing are checked through the delegate in `testPromiseWritesTheFile`.)
    func testPasteboardCarriesThePromise() throws {
        let (_, model) = makeModel()
        let provider: AttachmentPromiseProvider = AttachmentPromiseProvider.make(
            model: model, item: AttachmentDragItem(source: .message(1), index: 0, filename: "Q3 report.pdf", mime: "application/pdf"))
        let pasteboard: NSPasteboard = NSPasteboard(name: NSPasteboard.Name("kitte-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([provider]))

        let receivers: [NSFilePromiseReceiver] =
            (pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver]) ?? []
        XCTAssertEqual(receivers.count, 1)
        XCTAssertEqual(receivers.first?.fileTypes, [UTType.pdf.identifier])
        XCTAssertTrue(pasteboard.types?.contains(.fileURL) ?? false)
    }

    /// The layer over a chip takes the mouse: a press released in place clicks, a moved press does not.
    func testChipLayerClicksAndDrags() throws {
        let (service, model) = makeModel()
        _ = service
        let row: AttachmentsRow = AttachmentsRow(
            attachments: [AttachmentInfo(filename: "Q3 report.pdf", mime: "application/pdf", size: 4)],
            actions: AttachmentActions(model: model, messageID: 1))
        let host: NSHostingView<AttachmentsRow> = NSHostingView(rootView: row)
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 80), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let layer: AttachmentDragView = try XCTUnwrap(Self.find(AttachmentDragView.self, in: host))
        let centre: NSPoint = layer.convert(NSPoint(x: layer.bounds.midX, y: layer.bounds.midY), to: nil)
        XCTAssertTrue(host.hitTest(host.convert(centre, from: nil)) === layer, "the layer is on top of the chip")
        XCTAssertGreaterThan(layer.bounds.width, 100)
        XCTAssertEqual(layer.item, AttachmentDragItem(source: .message(1), index: 0, filename: "Q3 report.pdf", mime: "application/pdf"))

        var clicks: Int = 0
        layer.onClick = { clicks += 1 }
        layer.mouseDown(with: try Self.mouse(.leftMouseDown, at: centre, in: window))
        layer.mouseUp(with: try Self.mouse(.leftMouseUp, at: centre, in: window))
        XCTAssertEqual(clicks, 1)

        layer.mouseDown(with: try Self.mouse(.leftMouseDown, at: centre, in: window))
        layer.mouseUp(with: try Self.mouse(.leftMouseUp, at: NSPoint(x: centre.x, y: centre.y + 500), in: window))
        XCTAssertEqual(clicks, 1, "released outside the chip")

        XCTAssertFalse(AttachmentDragView.isDrag(from: .zero, to: NSPoint(x: 3, y: 2)))
        XCTAssertTrue(AttachmentDragView.isDrag(from: .zero, to: NSPoint(x: 4, y: 3)))
    }

    /// Find the first subview of a type.
    ///
    /// - Parameters:
    ///   - type: The view type.
    ///   - view: Where to look.
    /// - Returns: The view, if any.
    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T {
            return match
        }
        for subview in view.subviews {
            if let match = find(type, in: subview) {
                return match
            }
        }
        return nil
    }

    /// A mouse event in a window.
    ///
    /// - Parameters:
    ///   - type: The event type.
    ///   - point: Where, in window coordinates.
    ///   - window: The window.
    /// - Returns: The event.
    private static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
}
