import Foundation
import KitteCore
import XCTest

@testable import KitteUI

/// The remote content note (Figma 78:196): its text and links per state, and
/// the reader's transitions between blocked, loaded once and always.
@MainActor
final class RemoteContentTests: XCTestCase {
    /// A note for given counts.
    ///
    /// - Parameters:
    ///   - remote: The loading state.
    ///   - loadable: Whether loadable remote content exists.
    ///   - images: Remote images.
    ///   - trackers: Trackers stripped.
    ///   - sender: The sender's address.
    /// - Returns: The note.
    private func note(
        _ remote: RemoteLoading, loadable: Bool = true, images: UInt32 = 14, trackers: UInt32 = 3,
        sender: String = "anna@example.com"
    ) -> RemoteContentNote {
        RemoteContentNote(remote: remote, hasRemoteContent: loadable, remoteImages: images, trackers: trackers, sender: sender)
    }

    /// Blocked: counts with singulars, zero parts left out; Load once and Always.
    func testBlockedText() {
        XCTAssertEqual(note(.blocked).summary, "Remote content blocked · 14 images, 3 trackers")
        XCTAssertEqual(note(.blocked, images: 1, trackers: 1).summary, "Remote content blocked · 1 image, 1 tracker")
        XCTAssertEqual(note(.blocked, trackers: 0).summary, "Remote content blocked · 14 images")
        XCTAssertEqual(note(.blocked, images: 0).summary, "Remote content blocked · 3 trackers")
        XCTAssertEqual(note(.blocked, images: 0, trackers: 0).summary, "Remote content blocked")
        XCTAssertEqual(note(.blocked).actions, [.loadOnce, .alwaysForSender])
        XCTAssertEqual(note(.blocked).icon, .shield)
        XCTAssertFalse(note(.blocked).isSuccess)
        XCTAssertTrue(note(.blocked).isShown)
    }

    /// Loaded once and always for the sender.
    func testLoadedText() {
        XCTAssertEqual(note(.loadedOnce).summary, "Loaded for this message · 3 trackers blocked")
        XCTAssertEqual(note(.loadedOnce, trackers: 1).summary, "Loaded for this message · 1 tracker blocked")
        XCTAssertEqual(note(.loadedOnce, trackers: 0).summary, "Loaded for this message")
        XCTAssertEqual(note(.loadedOnce).actions, [.alwaysForSender, .blockAgain])
        XCTAssertEqual(note(.alwaysForSender).summary, "Always loaded for anna@example.com · 3 trackers blocked")
        XCTAssertEqual(note(.alwaysForSender, trackers: 0).summary, "Always loaded for anna@example.com")
        XCTAssertEqual(note(.alwaysForSender).actions, [.stop])
        XCTAssertEqual(note(.alwaysForSender).icon, .check)
        XCTAssertTrue(note(.alwaysForSender).isSuccess)
        XCTAssertEqual(RemoteContentAction.allCases.map(\.title), ["Load once", "Always for this sender", "Block again", "Stop"])
    }

    /// No sender: no "Always for this sender". Only trackers: the note shows
    /// without links. Nothing remote: no note.
    func testWhenShownAndWhichLinks() {
        XCTAssertEqual(note(.blocked, sender: "").actions, [.loadOnce])
        XCTAssertEqual(note(.loadedOnce, sender: "").actions, [.blockAgain])
        let trackersOnly: RemoteContentNote = note(.blocked, loadable: false, images: 0, trackers: 1)
        XCTAssertTrue(trackersOnly.isShown)
        XCTAssertEqual(trackersOnly.summary, "Remote content blocked · 1 tracker")
        XCTAssertEqual(trackersOnly.actions, [])
        XCTAssertFalse(note(.blocked, loadable: false, images: 0, trackers: 0).isShown)
        XCTAssertTrue(note(.alwaysForSender, loadable: false, images: 0, trackers: 0).isShown)
    }

    /// The reader moves between the states through the core: Load once renders
    /// with remote content, Block again without, Always sets the sender rule,
    /// Stop removes it and renders blocked.
    func testReaderTransitions() async throws {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1], to: 10)
        service.setRemote(images: 2, trackers: 1, sender: "anna@example.com", for: 1)
        let reader: ReaderModel = ReaderModel(service: service)
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertEqual(try body(reader).remote, .blocked)
        XCTAssertEqual(try body(reader).hasRemoteContent, true)

        try await reader.perform(.loadOnce, on: 1)
        XCTAssertEqual(try body(reader).remote, .loadedOnce)
        XCTAssertEqual(service.renderRequests.last?.allowRemote, true)

        try await reader.perform(.blockAgain, on: 1)
        XCTAssertEqual(try body(reader).remote, .blocked)
        XCTAssertEqual(service.renderRequests.last?.allowRemote, false)

        try await reader.perform(.alwaysForSender, on: 1)
        XCTAssertEqual(service.remoteSenderCalls.last?.address, "anna@example.com")
        XCTAssertEqual(service.remoteSenderCalls.last?.always, true)
        XCTAssertEqual(try body(reader).remote, .alwaysForSender)

        try await reader.perform(.stop, on: 1)
        XCTAssertEqual(service.remoteSenderCalls.last?.always, false)
        XCTAssertEqual(try body(reader).remote, .blocked)
        XCTAssertEqual(service.renderRequests.last?.allowRemote, false)
        XCTAssertEqual(service.mainThreadCalls, 0)
    }

    /// The rendered body of the reader's only message.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: The body.
    private func body(_ reader: ReaderModel) throws -> RenderedBody {
        guard case .loaded(let body) = reader.state.messages.first?.body else {
            throw NoBody()
        }
        return body
    }

    /// The reader has no rendered body.
    private struct NoBody: Error {}
}
