import AppKit
import WebKit

/// A message web view together with the WebKit-side objects that are fixed
/// when it is created: its locked-down configuration (with a non-persistent
/// data store of its own), the `rimu-cid` scheme handler, the navigation
/// guard, the image menu controller and the handlers of the quote toggle and
/// link hover scripts.
///
/// A kit shows one message at a time. Everything that belongs to that
/// message (the image loader, the callbacks, the page zoom, the appearance)
/// is set when the kit is lent and taken away again by `detach`, so that a
/// kit can be handed to another message by `MessageWebViewPool`.
@MainActor
final class MessageWebViewKit {
    /// The document a kit holds while it waits for a message.
    static let emptyDocument: String = "<html><body></body></html>"
    /// The loader of a kit that shows no message: it has no images.
    static let noLoader: CIDSchemeHandler.Loader = { _, _ in nil }

    /// The web view.
    let webView: MessageWebView.FittingWebView
    /// Serves `rimu-cid:` images; its loader and message change with the message shown.
    let schemeHandler: CIDSchemeHandler
    /// The web view's navigation delegate.
    let navigationGuard: NavigationGuard
    /// The web view's UI delegate, which makes the context menu's image items work.
    let imageMenu: ImageMenuController
    /// The quote toggle script's handler.
    let quoteToggle: QuoteToggleMessageHandler
    /// The link hover script's handler; it reports nothing while it has no callback.
    let linkHover: LinkHoverMessageHandler
    /// Whether the kit can show a message: `false` once its content process
    /// ended or the kit was retired.
    private(set) var isUsable: Bool = true
    /// Whether a message has the kit (set by the pool's `take`, cleared by
    /// its `giveBack`), so that a kit given back twice is taken once.
    var isLent: Bool = false
    /// Called once when the kit stops being usable because its content process ended.
    var onUnusable: (@MainActor () -> Void)?

    /// Build a kit the way a message web view is built: the locked-down
    /// configuration, both scripts, the delegates, no back and forward
    /// gestures, no link preview and no background of its own.
    ///
    /// - Parameter navigationGuard: The navigation delegate; tests pass one
    ///   that opens nothing outside the app.
    init(navigationGuard: NavigationGuard = NavigationGuard()) {
        self.navigationGuard = navigationGuard
        schemeHandler = CIDSchemeHandler(loader: MessageWebViewKit.noLoader)
        imageMenu = ImageMenuController()
        quoteToggle = QuoteToggleMessageHandler()
        linkHover = LinkHoverMessageHandler()
        let configuration: WKWebViewConfiguration = MessageWebViewConfiguration.make(schemeHandler: schemeHandler)
        LinkHoverScript.install(into: configuration, handler: linkHover)
        QuoteToggleScript.install(into: configuration, handler: quoteToggle)
        webView = MessageWebView.FittingWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = navigationGuard
        webView.uiDelegate = imageMenu
        webView.onWillOpenMenu = { [weak imageMenu] menu in imageMenu?.adapt(menu) }
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        MessageWebView.makeTransparent(webView)
        navigationGuard.onProcessTerminated = { [weak self] in
            self?.processTerminated()
        }
    }

    /// Note that the content process ended: the kit shows nothing any more.
    private func processTerminated() {
        guard isUsable else {
            return
        }
        isUsable = false
        let report: (@MainActor () -> Void)? = onUnusable
        onUnusable = nil
        report?()
    }

    /// Take everything of the message shown away from the kit: stop the
    /// load, drop the callbacks, the image loader and the message, and put
    /// the page zoom, the scrolling and the appearance back to what a new
    /// view has. The document itself is still loaded; `loadEmptyDocument`
    /// replaces it.
    func detach() {
        webView.stopLoading()
        navigationGuard.onFinish = nil
        navigationGuard.forgetAnnouncedLoads()
        imageMenu.onImage = nil
        imageMenu.reset()
        quoteToggle.onToggle = nil
        linkHover.onLinkHover = nil
        schemeHandler.messageID = nil
        schemeHandler.loader = MessageWebViewKit.noLoader
        webView.resetForReuse()
        if abs(webView.pageZoom - 1) > 0.0001 {
            webView.pageZoom = 1
        }
        webView.appearance = nil
    }

    /// Replace the kit's document with the empty one and wait until that
    /// load finished.
    ///
    /// - Parameter timeout: How long to wait.
    /// - Returns: Whether the empty document finished loading in time, in a
    ///   content process that is still there.
    func loadEmptyDocument(timeout: Duration) async -> Bool {
        await load(MessageWebViewKit.emptyDocument, timeout: timeout)
    }

    /// Load one of the app's own documents into a kit that shows no message
    /// and wait until that load finished.
    ///
    /// - Parameters:
    ///   - document: The document.
    ///   - timeout: How long to wait.
    /// - Returns: Whether the document finished loading in time, in a
    ///   content process that is still there; `false` at once when the load
    ///   was cancelled (a stopped earlier load used up its announcement).
    private func load(_ document: String, timeout: Duration) async -> Bool {
        guard isUsable else {
            return false
        }
        let navigationGuard: NavigationGuard = self.navigationGuard
        let webView: WKWebView = self.webView
        let finished: Bool = await Self.completes(within: timeout) { done in
            navigationGuard.forgetAnnouncedLoads()
            navigationGuard.expectInitialLoad()
            let navigation: WKNavigation? = webView.loadHTMLString(document, baseURL: nil)
            navigationGuard.onFinish = { [weak navigationGuard] _ in
                // Only this document's own finish counts.
                if navigation == nil || navigationGuard?.lastFinishedNavigation === navigation {
                    done(true)
                }
            }
            navigationGuard.onCancelledLoad = { done(false) }
        }
        navigationGuard.onFinish = nil
        navigationGuard.onCancelledLoad = nil
        return finished && isUsable
    }

    /// Remove everything the kit's data store holds (cookies, caches and
    /// every other kind of website data, from any time).
    ///
    /// - Parameter timeout: How long to wait.
    /// - Returns: Whether the store was emptied in time.
    func wipeData(timeout: Duration) async -> Bool {
        let store: WKWebsiteDataStore = webView.configuration.websiteDataStore
        return await Self.completes(within: timeout) { done in
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
                Task { @MainActor in done(true) }
            }
        }
    }

    /// Take the kit out of use for good: nothing loads into it any more and
    /// its script handlers are removed, so the web view and its content
    /// process can go. The view is left where it is in the view hierarchy:
    /// whoever shows it lets go of it.
    func retire() {
        isUsable = false
        onUnusable = nil
        detach()
        navigationGuard.onProcessTerminated = nil
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.onWillOpenMenu = nil
        QuoteToggleScript.uninstall(from: webView.configuration.userContentController)
        LinkHoverScript.uninstall(from: webView.configuration.userContentController)
    }

    /// Start some work that reports its end through a callback and wait for
    /// that end, but not longer than a given time.
    ///
    /// - Parameters:
    ///   - timeout: How long to wait.
    ///   - start: Starts the work; it calls the closure it is given when the
    ///     work ended, with whether it ended well (calls after the first, or
    ///     after the time ran out, do nothing).
    /// - Returns: Whether the work ended well and in time.
    private static func completes(
        within timeout: Duration, _ start: @MainActor (@escaping @MainActor (Bool) -> Void) -> Void
    ) async -> Bool {
        let outcome: Outcome = Outcome()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            outcome.continuation = continuation
            start { result in outcome.settle(result) }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                outcome.settle(false)
            }
        }
    }

    /// Resumes a continuation once, with the first result it is given.
    @MainActor
    private final class Outcome {
        /// The continuation, until it was resumed.
        var continuation: CheckedContinuation<Bool, Never>?

        /// Resume the continuation unless it already was.
        ///
        /// - Parameter result: Whether the work ended in time.
        func settle(_ result: Bool) {
            continuation?.resume(returning: result)
            continuation = nil
        }
    }
}

/// Keeps a few message web views ready, so that showing a message does not
/// wait for WebKit to build a view and start its content process.
///
/// A message body takes a kit (`take`) and gives it back when its view goes
/// away (`giveBack`). A returned kit is cleaned before another message can
/// get it: everything of the old message is taken off it at once
/// (`MessageWebViewKit.detach`), then the empty document is loaded and, once
/// that finished, the kit's data store is emptied. Only then is the kit a
/// spare again. A kit whose cleaning failed or ran out of time, or whose
/// content process ended, is dropped instead. The per-message state
/// (what is loaded, the measuring) is not in the kit at all: it lives in
/// `MessageWebView.Coordinator`, which is new for every message.
///
/// Two kinds of kit are never handed to another message and are dropped
/// when they come back: one whose mail was allowed remote content (its
/// data store talked to the mail's servers, and not everything a store
/// remembers about a server can be removed through WebKit's public
/// interface), and, with `reusesKits` off, every kit (each view then shows
/// one mail only, and the pool only saves the wait for a new view).
///
/// At most `capacity` spares are kept. `take` never waits: with no spare it
/// builds a kit on the spot, as the app did before the pool. After a kit was
/// taken, spares are built again a moment later, off the path of the message
/// being shown. A pool with capacity 0 (the state before `start`, and so the
/// state in unit tests) keeps nothing: every kit is built when asked for and
/// dropped when returned.
@MainActor
final class MessageWebViewPool {
    /// The app's pool. It keeps nothing until `start` is called at launch.
    static let shared: MessageWebViewPool = MessageWebViewPool()

    /// The spares the app keeps.
    static let defaultCapacity: Int = 2

    /// How many spares are kept at most.
    private(set) var capacity: Int
    /// Whether a kit that showed a mail may show another one after it was
    /// cleaned. Off, every returned kit is dropped and spares are only
    /// ever newly built ones.
    var reusesKits: Bool
    /// How long after a kit was taken the spares are built again; `nil`
    /// never builds spares by itself (only returned kits become spares).
    private let refillDelay: Duration?
    /// How long a kit may take to load the empty document, and again to
    /// empty its data store, before it is dropped.
    private let resetTimeout: Duration
    /// Builds a kit.
    private let makeKit: @MainActor () -> MessageWebViewKit
    /// The kits ready to be taken, oldest first.
    private var spares: [MessageWebViewKit] = []
    /// How many kits are being built or cleaned.
    private(set) var preparingCount: Int = 0
    /// The pending rebuild of spares.
    private var refillTask: Task<Void, Never>?

    /// How many kits are ready to be taken.
    var spareCount: Int {
        spares.count
    }

    /// Create a pool.
    ///
    /// - Parameters:
    ///   - capacity: How many spares to keep; 0 keeps none.
    ///   - refillDelay: How long after a kit was taken spares are built
    ///     again; `nil` for never.
    ///   - resetTimeout: How long each step of cleaning a kit may take.
    ///   - reusesKits: Whether a kit that showed a mail may show another one.
    ///   - makeKit: Builds a kit.
    init(
        capacity: Int = 0, refillDelay: Duration? = .milliseconds(400), resetTimeout: Duration = .seconds(5),
        reusesKits: Bool = true, makeKit: @escaping @MainActor () -> MessageWebViewKit = { MessageWebViewKit() }
    ) {
        self.reusesKits = reusesKits
        self.capacity = max(0, capacity)
        self.refillDelay = refillDelay
        self.resetTimeout = resetTimeout
        self.makeKit = makeKit
    }

    /// Whether showing a document may make the web view talk to a server:
    /// its Content-Security-Policy (the first in the document, which the
    /// core writes at the top of the head) names a network source
    /// somewhere, or it has no policy at all. A view that showed such a
    /// document is not handed to another message.
    ///
    /// - Parameter document: The document being shown.
    /// - Returns: `false` only for a document whose policy keeps every
    ///   load inside the app (`data:`, `rimu-cid:`, inline styles).
    nonisolated static func mayReachTheNetwork(_ document: String) -> Bool {
        guard let meta = document.range(of: "http-equiv=\"Content-Security-Policy\" content=\""),
            let end = document[meta.upperBound...].firstIndex(of: "\"")
        else { return true }
        for directive in document[meta.upperBound..<end].split(separator: ";") {
            for source in directive.split(separator: " ").dropFirst() {
                let word: String = source.lowercased()
                if word == "*" || word.hasPrefix("http") || word.hasPrefix("ws") || word.contains("//") || word.contains(".") {
                    return true
                }
            }
        }
        return false
    }

    /// Start keeping spares and build the first ones now, so that the first
    /// message opened does not pay for WebKit's cold start. Called once at
    /// app launch.
    ///
    /// - Parameters:
    ///   - capacity: How many spares to keep.
    ///   - prewarm: How many of them to build right away; the rest are
    ///     built after the first kit was taken.
    func start(capacity: Int = MessageWebViewPool.defaultCapacity, prewarm: Int = 1) {
        self.capacity = max(0, capacity)
        self.prewarm(prewarm)
    }

    /// Stop keeping spares: the ones there are retired, and kits given back
    /// from now on are dropped. For tests that started the app's pool.
    func stop() {
        capacity = 0
        refillTask?.cancel()
        refillTask = nil
        for spare in spares {
            spare.retire()
        }
        spares = []
    }

    /// Build spares now, without waiting for a kit to be taken.
    ///
    /// - Parameter count: How many to build; never more than there is room for.
    func prewarm(_ count: Int) {
        var left: Int = count
        while left > 0, spares.count + preparingCount < capacity {
            prepareNewKit()
            left -= 1
        }
    }

    /// Take a kit for a message: a spare when there is one, else a new one.
    ///
    /// - Returns: A kit that shows the empty document (a spare) or nothing
    ///   yet (a new one), with nothing of any message on it.
    func take() -> MessageWebViewKit {
        var taken: MessageWebViewKit?
        while taken == nil, !spares.isEmpty {
            let spare: MessageWebViewKit = spares.removeFirst()
            spare.onUnusable = nil
            if spare.isUsable {
                taken = spare
            } else {
                spare.retire()
            }
        }
        scheduleRefill()
        let kit: MessageWebViewKit = taken ?? makeKit()
        kit.isLent = true
        return kit
    }

    /// Give a kit back when its message's view goes away. Everything of the
    /// message is taken off it before this returns; it becomes a spare once
    /// it holds the empty document and an empty data store. A kit that is
    /// not lent (given back before) is left alone.
    ///
    /// - Parameters:
    ///   - kit: A kit from `take`.
    ///   - reusable: `false` when the kit must not show another mail (its
    ///     mail was allowed remote content): it is dropped.
    func giveBack(_ kit: MessageWebViewKit, reusable: Bool = true) {
        guard kit.isLent else {
            return
        }
        kit.isLent = false
        kit.detach()
        // One more than the capacity may be cleaned at a time: a message
        // that replaces another may give its kit back just before it takes
        // a spare. `admit` drops what is too many.
        guard reusable, reusesKits, kit.isUsable, capacity > 0, spares.count + preparingCount <= capacity else {
            kit.retire()
            scheduleRefill()
            return
        }
        preparingCount += 1
        let timeout: Duration = resetTimeout
        Task { @MainActor [weak self] in
            // The view may still be on screen while its body leaves (a
            // transition): it keeps its content until it is out of the window.
            var waits: Int = 0
            while kit.webView.window != nil, waits < 50 {
                try? await Task.sleep(for: .milliseconds(20))
                waits += 1
            }
            kit.webView.removeFromSuperview()
            kit.webView.setFrameSize(.zero)
            var clean: Bool = await kit.loadEmptyDocument(timeout: timeout)
            if clean {
                clean = await kit.wipeData(timeout: timeout)
            }
            guard let self else {
                kit.retire()
                return
            }
            self.preparingCount -= 1
            self.admit(kit, clean: clean)
        }
    }

    /// Wait until no kit is being built or cleaned and no rebuild is
    /// pending. For tests.
    func settle() async {
        while preparingCount > 0 || refillTask != nil {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Make a prepared kit a spare, or drop it when it is not clean, not
    /// usable any more or one too many.
    ///
    /// - Parameters:
    ///   - kit: The kit.
    ///   - clean: Whether it holds the empty document and an empty data store.
    private func admit(_ kit: MessageWebViewKit, clean: Bool) {
        guard clean, kit.isUsable, spares.count < capacity else {
            kit.retire()
            return
        }
        kit.onUnusable = { [weak self, weak kit] in
            guard let self, let kit else {
                return
            }
            self.spares.removeAll { $0 === kit }
            kit.retire()
        }
        spares.append(kit)
    }

    /// Build a kit, load the empty document into it and make it a spare.
    private func prepareNewKit() {
        preparingCount += 1
        let kit: MessageWebViewKit = makeKit()
        let timeout: Duration = resetTimeout
        Task { @MainActor [weak self] in
            let loaded: Bool = await kit.loadEmptyDocument(timeout: timeout)
            guard let self else {
                kit.retire()
                return
            }
            self.preparingCount -= 1
            self.admit(kit, clean: loaded)
        }
    }

    /// Build the missing spares a moment from now, unless that is already
    /// planned or nothing is missing.
    private func scheduleRefill() {
        guard let delay: Duration = refillDelay, refillTask == nil, spares.count + preparingCount < capacity else {
            return
        }
        refillTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self else {
                return
            }
            self.refillTask = nil
            self.prewarm(self.capacity)
        }
    }
}
