import AppKit
import WebKit
import XCTest

@testable import RimuUI

/// The bookkeeping of `MessageWebViewPool`: what it builds, keeps, hands out
/// and drops. The kits are real (each owns a web view), but no mail is
/// shown; `WebViewReuseTests` covers what a reused view shows.
@MainActor
final class MessageWebViewPoolTests: XCTestCase {
    /// Counts the kits a pool built.
    @MainActor
    private final class Factory {
        /// The kits built, in order.
        var built: [MessageWebViewKit] = []

        /// Build a kit that opens nothing outside the app.
        ///
        /// - Returns: The kit.
        func make() -> MessageWebViewKit {
            let kit: MessageWebViewKit = MessageWebViewKit(navigationGuard: NavigationGuard(openExternally: { _ in }))
            built.append(kit)
            return kit
        }
    }

    /// Make a pool on a counting factory.
    ///
    /// - Parameters:
    ///   - capacity: How many spares it keeps.
    ///   - refillDelay: How long after a kit was taken it builds spares again; `nil` for never.
    ///   - resetTimeout: How long each step of cleaning a kit may take.
    /// - Returns: The pool and its factory.
    private func pool(
        capacity: Int, refillDelay: Duration? = nil, resetTimeout: Duration = .seconds(5)
    ) -> (MessageWebViewPool, Factory) {
        let factory: Factory = Factory()
        let pool: MessageWebViewPool = MessageWebViewPool(
            capacity: capacity, refillDelay: refillDelay, resetTimeout: resetTimeout, makeKit: { factory.make() })
        return (pool, factory)
    }

    /// The app's pool keeps nothing until it is started, so unit tests that
    /// show a message build no web views behind their back.
    func testSharedPoolKeepsNothingBeforeStart() {
        XCTAssertEqual(MessageWebViewPool.shared.capacity, 0)
        XCTAssertEqual(MessageWebViewPool.shared.spareCount, 0)
        XCTAssertEqual(MessageWebViewPool.shared.preparingCount, 0)
        XCTAssertEqual(MessageWebViewPool.defaultCapacity, 2)
    }

    /// With capacity 0 every kit is built when asked for and retired when
    /// given back: the app's behaviour before the pool.
    func testCapacityZeroBuildsAndDrops() async {
        let (pool, factory) = pool(capacity: 0, refillDelay: .zero)
        let first: MessageWebViewKit = pool.take()
        let second: MessageWebViewKit = pool.take()
        XCTAssertFalse(first === second)
        XCTAssertEqual(factory.built.count, 2)
        pool.giveBack(first)
        await pool.settle()
        XCTAssertEqual(pool.spareCount, 0)
        XCTAssertFalse(first.isUsable, "a kit given back to a pool that keeps none is retired")
        XCTAssertNil(first.webView.navigationDelegate)
        XCTAssertTrue(second.isUsable)
        pool.prewarm(3)
        XCTAssertEqual(pool.preparingCount, 0, "nothing is built ahead either")
        second.retire()
    }

    /// A new kit is a locked-down message web view with the scripts, their handlers and nothing of a message.
    func testKitIsALockedDownMessageWebView() {
        let kit: MessageWebViewKit = MessageWebViewKit(navigationGuard: NavigationGuard(openExternally: { _ in }))
        defer { kit.retire() }
        let configuration: WKWebViewConfiguration = kit.webView.configuration
        XCTAssertFalse(configuration.defaultWebpagePreferences.allowsContentJavaScript)
        XCTAssertFalse(configuration.websiteDataStore.isPersistent)
        XCTAssertEqual(configuration.userContentController.userScripts.count, 3, "the hover, the quote and the page background script")
        XCTAssertTrue(kit.webView.navigationDelegate === kit.navigationGuard)
        XCTAssertTrue(kit.webView.uiDelegate === kit.imageMenu)
        XCTAssertFalse(kit.webView.allowsBackForwardNavigationGestures)
        XCTAssertFalse(kit.webView.allowsLinkPreview)
        XCTAssertNil(kit.schemeHandler.messageID)
        XCTAssertNil(kit.linkHover.onLinkHover)
        XCTAssertNil(kit.quoteToggle.onToggle)
        XCTAssertNil(kit.imageMenu.onImage)
        XCTAssertTrue(kit.isUsable)
    }

    /// Two kits never share a data store.
    func testEveryKitHasItsOwnDataStore() {
        let (pool, _) = pool(capacity: 0)
        let first: MessageWebViewKit = pool.take()
        let second: MessageWebViewKit = pool.take()
        defer {
            first.retire()
            second.retire()
        }
        XCTAssertFalse(first.webView.configuration.websiteDataStore === second.webView.configuration.websiteDataStore)
    }

    /// Starting the pool builds the asked number of spares ahead, each
    /// holding the empty document, and never more than the capacity.
    func testStartPrewarms() async throws {
        let (pool, factory) = pool(capacity: 0)
        pool.start(capacity: 2, prewarm: 1)
        XCTAssertEqual(pool.capacity, 2)
        XCTAssertEqual(pool.preparingCount, 1)
        XCTAssertEqual(pool.spareCount, 0, "a kit is a spare only once the empty document finished loading")
        await pool.settle()
        XCTAssertEqual(pool.spareCount, 1)
        XCTAssertEqual(factory.built.count, 1)
        let html: Any? = try await factory.built[0].webView.evaluateJavaScript("document.documentElement.outerHTML")
        XCTAssertEqual(html as? String,"<html><head></head><body></body></html>")

        pool.prewarm(5)
        await pool.settle()
        XCTAssertEqual(pool.spareCount, 2)
        XCTAssertEqual(factory.built.count, 2)
        for kit in factory.built {
            kit.retire()
        }
    }

    /// Taking hands out the oldest spare, builds a kit only when there is
    /// none, and builds the missing spares again after the delay.
    func testTakeUsesSparesThenBuildsAndRefills() async {
        let (pool, factory) = pool(capacity: 2, refillDelay: .milliseconds(30))
        pool.prewarm(2)
        await pool.settle()
        XCTAssertEqual(factory.built.count, 2)

        let first: MessageWebViewKit = pool.take()
        // Whichever of the two finished loading first is the oldest spare.
        XCTAssertTrue(first === factory.built[0] || first === factory.built[1])
        XCTAssertEqual(pool.spareCount, 1)
        XCTAssertEqual(factory.built.count, 2, "nothing is built in the turn a kit is taken")
        let second: MessageWebViewKit = pool.take()
        XCTAssertTrue(second === factory.built[0] || second === factory.built[1])
        XCTAssertFalse(second === first)
        let third: MessageWebViewKit = pool.take()
        XCTAssertEqual(factory.built.count, 3, "with no spare the kit is built on the spot")
        XCTAssertTrue(third === factory.built[2])
        XCTAssertEqual(pool.spareCount, 0)

        await pool.settle()
        XCTAssertEqual(pool.spareCount, 2, "the spares are back")
        XCTAssertEqual(factory.built.count, 5)
        for kit in factory.built {
            kit.retire()
        }
    }

    /// A kit given back is not a spare at once: it is cleaned first, and
    /// what its message set on it is gone before `giveBack` returns.
    func testGivenBackKitIsCleanedBeforeItIsASpare() async {
        let (pool, _) = pool(capacity: 1)
        let kit: MessageWebViewKit = pool.take()
        kit.schemeHandler.messageID = 7
        kit.linkHover.onLinkHover = { _ in }
        kit.quoteToggle.onToggle = { _ in }
        kit.imageMenu.onImage = { _, _ in }
        kit.navigationGuard.onFinish = { _ in }
        kit.navigationGuard.expectInitialLoad()
        kit.webView.pageZoom = 0.6
        kit.webView.scrollsSideways = true
        kit.webView.passesScrollToParent = true
        kit.webView.onSizeChange = { _ in }
        kit.webView.appearance = NSAppearance(named: .aqua)

        pool.giveBack(kit)
        XCTAssertEqual(pool.spareCount, 0)
        XCTAssertEqual(pool.preparingCount, 1)
        XCTAssertNil(kit.schemeHandler.messageID)
        XCTAssertNil(kit.linkHover.onLinkHover)
        XCTAssertNil(kit.quoteToggle.onToggle)
        XCTAssertNil(kit.imageMenu.onImage)
        XCTAssertEqual(kit.webView.pageZoom, 1, accuracy: 0.001)
        XCTAssertFalse(kit.webView.scrollsSideways)
        XCTAssertFalse(kit.webView.passesScrollToParent)
        XCTAssertNil(kit.webView.onSizeChange)
        XCTAssertNil(kit.webView.appearance)

        await pool.settle()
        XCTAssertEqual(pool.spareCount, 1)
        XCTAssertFalse(kit.navigationGuard.awaitingInitialLoad, "no announced load is left over")
        XCTAssertNil(kit.navigationGuard.onFinish)
        XCTAssertTrue(pool.take() === kit)
        kit.retire()
    }

    /// With reuse off, a kit shows one mail only: given back it is retired,
    /// and the spare is a newly built one.
    func testWithoutReuseEveryReturnedKitIsDropped() async {
        let factory: Factory = Factory()
        let pool: MessageWebViewPool = MessageWebViewPool(
            capacity: 1, refillDelay: .milliseconds(10), reusesKits: false, makeKit: { factory.make() })
        pool.prewarm(1)
        await pool.settle()
        let shown: MessageWebViewKit = pool.take()
        XCTAssertTrue(shown.isLent)
        await pool.settle()
        XCTAssertEqual(pool.spareCount, 1, "a new spare was built after the take")
        pool.giveBack(shown)
        XCTAssertFalse(shown.isLent)
        XCTAssertFalse(shown.isUsable)
        await pool.settle()
        XCTAssertEqual(pool.spareCount, 1)
        let next: MessageWebViewKit = pool.take()
        XCTAssertFalse(next === shown)
        XCTAssertEqual(factory.built.count, 2)
        await pool.settle()
        for kit in factory.built {
            kit.retire()
        }
    }

    /// A kit given back twice is cleaned and kept once, and a kit the pool
    /// did not lend is left alone.
    func testKitGivenBackTwiceIsKeptOnce() async {
        let (pool, _) = pool(capacity: 2)
        let kit: MessageWebViewKit = pool.take()
        pool.giveBack(kit)
        pool.giveBack(kit)
        XCTAssertEqual(pool.preparingCount, 1)
        await pool.settle()
        XCTAssertEqual(pool.spareCount, 1)
        pool.giveBack(kit)
        await pool.settle()
        XCTAssertEqual(pool.spareCount, 1)
        XCTAssertTrue(pool.take() === kit)
        XCTAssertFalse(pool.take() === kit)
    }

    /// A kit given back as not reusable (its mail was allowed remote content) is dropped.
    func testKitMarkedNotReusableIsDropped() async {
        let (pool, _) = pool(capacity: 2)
        let kit: MessageWebViewKit = pool.take()
        pool.giveBack(kit, reusable: false)
        await pool.settle()
        XCTAssertEqual(pool.spareCount, 0)
        XCTAssertFalse(kit.isUsable)
    }

    /// A kit whose cleaning does not end in time is dropped, not kept.
    func testKitThatIsNotCleanInTimeIsDropped() async {
        let (pool, _) = pool(capacity: 1, resetTimeout: .zero)
        let kit: MessageWebViewKit = pool.take()
        pool.giveBack(kit)
        await pool.settle()
        XCTAssertEqual(pool.spareCount, 0)
        XCTAssertFalse(kit.isUsable)
        XCTAssertEqual(kit.webView.configuration.userContentController.userScripts.count, 0, "a retired kit has no scripts left")
    }

    /// More kits given back than the pool keeps: the extras are retired.
    func testExtrasAreDropped() async {
        let (pool, _) = pool(capacity: 2)
        let kits: [MessageWebViewKit] = (0..<5).map { _ in pool.take() }
        for kit in kits {
            pool.giveBack(kit)
        }
        await pool.settle()
        XCTAssertEqual(pool.spareCount, 2)
        XCTAssertEqual(kits.filter(\.isUsable).count, 2)
        for kit in kits {
            kit.retire()
        }
    }

    /// A message that replaces another may give its kit back just before
    /// it takes a spare; the returned kit is still kept then.
    func testKitReturnedJustBeforeATakeIsKept() async {
        let (pool, factory) = pool(capacity: 1)
        pool.prewarm(1)
        await pool.settle()
        let shown: MessageWebViewKit = pool.take()
        pool.prewarm(1)
        await pool.settle()
        XCTAssertEqual(pool.spareCount, 1)

        pool.giveBack(shown)
        let next: MessageWebViewKit = pool.take()
        XCTAssertFalse(next === shown)
        await pool.settle()
        XCTAssertEqual(pool.spareCount, 1)
        XCTAssertTrue(shown.isUsable, "the returned kit took the place of the one taken")
        XCTAssertEqual(factory.built.count, 2)
        for kit in factory.built {
            kit.retire()
        }
    }

    /// A spare whose content process ended is dropped at once and never handed out.
    func testSpareWithoutAProcessIsDropped() async {
        let (pool, factory) = pool(capacity: 2)
        pool.prewarm(2)
        await pool.settle()
        let dead: MessageWebViewKit = factory.built[0]
        dead.navigationGuard.webViewWebContentProcessDidTerminate(dead.webView)
        XCTAssertEqual(pool.spareCount, 1)
        XCTAssertFalse(dead.isUsable)
        XCTAssertTrue(pool.take() === factory.built[1])
        factory.built[1].retire()
    }
}
