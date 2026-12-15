import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The remote content note naming the trackers (Figma 201:24071) and the
/// trackers popover's rows (Figma 201:24144).
@MainActor
final class TrackerNamingTests: XCTestCase {
    /// A note with named trackers.
    ///
    /// - Parameters:
    ///   - remote: The loading state.
    ///   - loadable: Whether loadable remote content exists.
    ///   - images: Remote images.
    ///   - trackers: Trackers stripped.
    ///   - names: The distinct vendors, in order of first appearance.
    /// - Returns: The note.
    private func note(
        _ remote: RemoteLoading, loadable: Bool = true, images: UInt32 = 14, trackers: UInt32 = 3,
        names: [String] = ["Mailchimp", "HubSpot", "Google Analytics"]
    ) -> RemoteContentNote {
        RemoteContentNote(
            remote: remote, hasRemoteContent: loadable, remoteImages: images, trackers: trackers,
            sender: "hello@northside.example", trackerNames: names)
    }

    /// Blocked: the summary ends in " ·" and the link counts and names the trackers.
    func testBlockedNamesTheTrackers() {
        let blocked: RemoteContentNote = note(.blocked)
        XCTAssertEqual(blocked.summary, "Remote content blocked · 14 images ·")
        XCTAssertEqual(blocked.trackersLink, "3 trackers: Mailchimp, HubSpot +1")
        XCTAssertEqual(blocked.actions, [.loadOnce, .alwaysForSender])
    }

    /// Loaded once: "N trackers blocked: …". An always-loaded sender's
    /// sentence has no trackers in it: its popover lists them.
    func testLoadedNamesTheTrackers() {
        XCTAssertEqual(note(.loadedOnce).summary, "Loaded for this message ·")
        XCTAssertEqual(note(.loadedOnce).trackersLink, "3 trackers blocked: Mailchimp, HubSpot +1")
        XCTAssertEqual(note(.blocked).trackersCountLink, "3 trackers", "the short form of a narrow line")
        XCTAssertEqual(note(.loadedOnce).trackersCountLink, "3 trackers blocked")
        XCTAssertEqual(note(.alwaysForSender).summary, "Always loaded for hello@northside.example.")
        XCTAssertEqual(note(.alwaysForSender).place, .senderRow)
    }

    /// Only trackers: "Remote content blocked ·" and "1 tracker: Mailchimp", no actions.
    func testTrackersOnly() {
        let only: RemoteContentNote = note(.blocked, loadable: false, images: 0, trackers: 1, names: ["Mailchimp"])
        XCTAssertEqual(only.place, .banner)
        XCTAssertEqual(only.summary, "Remote content blocked ·")
        XCTAssertEqual(only.trackersLink, "1 tracker: Mailchimp")
        XCTAssertEqual(only.actions, [])
    }

    /// At most two names, then "+N" for the other vendors; one or two names have no "+".
    func testAtMostTwoNames() {
        XCTAssertEqual(note(.blocked, trackers: 1, names: ["Mailchimp"]).trackersLink, "1 tracker: Mailchimp")
        XCTAssertEqual(note(.blocked, trackers: 2, names: ["Mailchimp", "HubSpot"]).trackersLink, "2 trackers: Mailchimp, HubSpot")
        XCTAssertEqual(
            note(.blocked, trackers: 6, names: ["A", "B", "C", "D", "E"]).trackersLink, "6 trackers: A, B +3")
        XCTAssertEqual(note(.loadedOnce, trackers: 1, names: ["Mailchimp"]).trackersLink, "1 tracker blocked: Mailchimp")
    }

    /// Mixed: the count covers every tracker, the names only the named ones.
    func testMixedCountsAllAndNamesTheNamed() {
        let mixed: RemoteContentNote = note(.blocked, images: 0, trackers: 3, names: ["Mailchimp"])
        XCTAssertEqual(mixed.summary, "Remote content blocked ·")
        XCTAssertEqual(mixed.trackersLink, "3 trackers: Mailchimp")
    }

    /// No vendor names: the plain form with no link.
    func testNoNamesIsThePlainForm() {
        let plain: RemoteContentNote = note(.blocked, trackers: 2, names: [])
        XCTAssertNil(plain.trackersLink)
        XCTAssertEqual(plain.summary, "Remote content blocked · 14 images, 2 trackers")
        XCTAssertNil(note(.loadedOnce, names: []).trackersLink)
        XCTAssertEqual(note(.loadedOnce, names: []).summary, "Loaded for this message · 3 trackers blocked")
    }

    /// Names without a count (cannot happen) show no link.
    func testNamesWithoutTrackersShowNoLink() {
        XCTAssertNil(note(.loadedOnce, trackers: 0, names: ["Mailchimp"]).trackersLink)
        XCTAssertEqual(note(.loadedOnce, trackers: 0, names: ["Mailchimp"]).summary, "Loaded for this message")
    }

    /// The note of a rendered body carries its names and blocked trackers.
    func testNoteFromRenderedBody() {
        let trackers: [BlockedTracker] = [
            BlockedTracker(vendor: "Mailchimp", host: "list-manage.com"),
            BlockedTracker(vendor: nil, host: "t.example"),
        ]
        let body: RenderedBody = RenderedBody(
            document: "", hasRemoteContent: false, remoteImages: 0, trackers: 2, trackerNames: ["Mailchimp"],
            blockedTrackers: trackers, remote: .blocked, sender: "", senderTrust: .noSender, needsLightPaper: false)
        let note: RemoteContentNote = RemoteContentNote(body: body)
        XCTAssertEqual(note.trackersLink, "2 trackers: Mailchimp")
        XCTAssertEqual(note.blockedTrackers, trackers)
    }

    /// Popover rows: the vendor and host, or the host alone for an unnamed tracker.
    func testPopoverRows() {
        let rows: [TrackerRow] = TrackerRow.rows(of: [
            BlockedTracker(vendor: "Mailchimp", host: "list-manage.com"),
            BlockedTracker(vendor: nil, host: "t.example"),
        ])
        XCTAssertEqual(rows.map(\.title), ["Mailchimp", "t.example"])
        XCTAssertEqual(rows.map(\.host), ["list-manage.com", nil])
        XCTAssertEqual(Set(rows.map(\.id)).count, 2)
    }

    /// The reader opens the popover for one message at a time; Esc, a click
    /// away or another message close it.
    func testReaderOpensAndClosesThePopover() {
        let reader: ReaderModel = ReaderModel(service: FakeMailService())
        XCTAssertNil(reader.trackersPopover)
        reader.toggleTrackers(for: 7)
        XCTAssertEqual(reader.trackersPopover, 7)
        reader.toggleTrackers(for: 7)
        XCTAssertNil(reader.trackersPopover)
        reader.toggleTrackers(for: 7)
        reader.toggleTrackers(for: 8)
        XCTAssertEqual(reader.trackersPopover, 8)
        reader.closeTrackers()
        XCTAssertNil(reader.trackersPopover)
        reader.toggleTrackers(for: 9)
        reader.clear()
        XCTAssertNil(reader.trackersPopover)
    }

    /// A tracker with no known vendor (a 1 px image from a host that is not
    /// on the list) is still a link, by its count alone, so the popover can
    /// say where it pointed.
    func testUnnamedTrackersAreStillALink() {
        let pixel: BlockedTracker = BlockedTracker(vendor: nil, host: "click.example.com")
        let blocked: RemoteContentNote = RemoteContentNote(
            remote: .blocked, hasRemoteContent: true, remoteImages: 19, trackers: 1, sender: "a@example.com",
            trackerNames: [], blockedTrackers: [pixel])
        XCTAssertEqual(blocked.summary, "Remote content blocked · 19 images ·")
        XCTAssertEqual(blocked.trackersLink, "1 tracker")

        let loaded: RemoteContentNote = RemoteContentNote(
            remote: .loadedOnce, hasRemoteContent: true, remoteImages: 19, trackers: 2, sender: "a@example.com",
            trackerNames: [], blockedTrackers: [pixel])
        XCTAssertEqual(loaded.summary, "Loaded for this message ·")
        XCTAssertEqual(loaded.trackersLink, "2 trackers blocked")

        let only: RemoteContentNote = RemoteContentNote(
            remote: .blocked, hasRemoteContent: false, remoteImages: 0, trackers: 1, sender: "",
            trackerNames: [], blockedTrackers: [pixel])
        XCTAssertEqual(only.summary, "Remote content blocked ·")
        XCTAssertEqual(only.trackersLink, "1 tracker")
        XCTAssertEqual(TrackerRow.rows(of: [pixel]).map(\.title), ["click.example.com"])
    }
}
