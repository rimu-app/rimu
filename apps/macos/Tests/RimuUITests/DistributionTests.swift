import XCTest

@testable import RimuUI

/// Records what is opened.
@MainActor
final class FakeSystemOpener: SystemOpener {
    /// Whether links are refused.
    var refusesLinks: Bool = false
    /// The links and app identifiers asked for, in order.
    var opened: [String] = []

    /// Record the link; refuse it if asked to.
    func open(_ url: URL) async throws {
        opened.append(url.absoluteString)
        if refusesLinks {
            throw CocoaError(.fileNoSuchFile)
        }
    }

    /// Record the app.
    func openApp(_ bundleIdentifier: String) async throws {
        opened.append(bundleIdentifier)
    }
}

/// What the download and the build for the App Store do differently.
@MainActor
final class DistributionTests: XCTestCase {
    /// The build is the one it was compiled as.
    func testCurrent() {
        #if APP_STORE
        XCTAssertEqual(Distribution.current, .appStore)
        #else
        XCTAssertEqual(Distribution.current, .download)
        #endif
    }

    /// Only the download updates itself and becomes the default mail app.
    func testWhatEachMayDo() {
        XCTAssertEqual(Distribution.allCases.filter(\.updatesItself), [.download])
        XCTAssertEqual(Distribution.allCases.filter(\.canBecomeDefaultMailApp), [.download])
    }

    /// The window about a newer database offers the updates each build has; the other problems are the same.
    func testTheWayOnFromANewerDatabase() {
        XCTAssertEqual(StartProblem.newerVersion.actionTitle(in: .download), "Check for Updates")
        XCTAssertEqual(StartProblem.newerVersion.actionTitle(in: .appStore), "Open App Store")
        for distribution in Distribution.allCases {
            XCTAssertEqual(StartProblem.damaged(backup: nil).actionTitle(in: distribution), "Restore")
            XCTAssertEqual(StartProblem.diskFull.actionTitle(in: distribution), "Try Again")
        }
    }

    /// Each place is opened by its link, and by its app alone when the link is refused.
    func testPlacesOpenByLinkElseByApp() async {
        for place in SystemPlace.allCases {
            let opener: FakeSystemOpener = FakeSystemOpener()
            await place.open(with: opener)
            XCTAssertEqual(opener.opened, [place.link])
            opener.refusesLinks = true
            opener.opened = []
            await place.open(with: opener)
            XCTAssertEqual(opener.opened, [place.link, place.appIdentifier])
        }
    }

    /// This Mac's Mail and App Store handle the links (nothing is opened).
    func testTheAppsHandleTheLinks() throws {
        for place in SystemPlace.allCases {
            let url: URL = try XCTUnwrap(URL(string: place.link))
            let app: URL = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: url), place.link)
            XCTAssertEqual(Bundle(url: app)?.bundleIdentifier, place.appIdentifier)
        }
    }
}
