import AppKit
import RimuCore
import WebKit

/// Puts a print job on paper (or into a PDF).
@MainActor
public protocol MailPrinting {
    /// Print a job.
    ///
    /// - Parameters:
    ///   - job: The page.
    ///   - loader: Loads the printed messages' inline images.
    /// - Returns: `false` when the page could not be laid out or printed;
    ///   `true` otherwise, also when the person cancelled the dialog.
    func print(_ job: PrintJob, loader: @escaping CIDSchemeHandler.Loader) async -> Bool
}

/// Prints nothing and says it went well (tests, `swift run`).
public struct NoPrinter: MailPrinting {
    /// Create one.
    public init() {}

    /// Do nothing.
    ///
    /// - Parameters:
    ///   - job: Ignored.
    ///   - loader: Ignored.
    /// - Returns: `true`.
    public func print(_ job: PrintJob, loader: @escaping CIDSchemeHandler.Loader) async -> Bool {
        true
    }
}

/// Prints a job through WebKit: the page loads in a web view of its own,
/// off screen and locked down like the message view (no JavaScript, no
/// persistent data), always in the light appearance, and the system's print
/// dialog opens as a sheet on the window with the keyboard. "Save as PDF" is
/// the dialog's own PDF menu; the job's title is the suggested file name.
@MainActor
public final class WebMessagePrinter: MailPrinting {
    /// Where a print goes.
    public enum Destination: Equatable, Sendable {
        /// The system's print dialog.
        case dialog
        /// Straight into a PDF file, with no dialog (development snapshots, tests).
        case file(URL)
    }

    /// The paper's margins in points, on every side (Figma 54).
    public static let margin: CGFloat = 54
    /// How long a page may take to load before the print is given up.
    public static let loadTimeout: Duration = .seconds(30)

    /// Where prints go.
    private let destination: Destination
    /// The prints in progress, kept alive until their operation ends.
    private var running: [ObjectIdentifier: Run] = [:]

    /// Create a printer.
    ///
    /// - Parameter destination: Where prints go.
    public init(destination: Destination = .dialog) {
        self.destination = destination
    }

    /// The print settings for a job: the system's defaults (the person's
    /// paper and printer) with 54 pt margins, the page fitted to the paper's
    /// width, starting at the top left.
    ///
    /// - Parameter destination: Where the print goes.
    /// - Returns: The settings.
    static func printInfo(for destination: Destination) -> NSPrintInfo {
        // A copy: the app's shared settings stay as the system has them.
        let info: NSPrintInfo = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.topMargin = margin
        info.bottomMargin = margin
        info.leftMargin = margin
        info.rightMargin = margin
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        switch destination {
        case .dialog:
            break
        case .file(let url):
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        }
        return info
    }

    /// Print a job: load its page, then run the print operation.
    ///
    /// - Parameters:
    ///   - job: The page.
    ///   - loader: Loads the printed messages' inline images; each image is
    ///     looked for in the printed messages in order.
    /// - Returns: `false` when the page did not load or the operation failed.
    public func print(_ job: PrintJob, loader: @escaping CIDSchemeHandler.Loader) async -> Bool {
        let info: NSPrintInfo = Self.printInfo(for: destination)
        let width: CGFloat = max(info.paperSize.width - info.leftMargin - info.rightMargin, 200)
        let frame: NSRect = NSRect(x: 0, y: 0, width: width, height: 700)
        let messageIDs: [UInt64] = job.messageIDs
        let schemeHandler: CIDSchemeHandler = CIDSchemeHandler(loader: { _, contentID in
            for id: UInt64 in messageIDs {
                if let image = try? await loader(id, contentID) {
                    return image
                }
            }
            return nil
        })
        let webView: WKWebView = WKWebView(
            frame: frame, configuration: MessageWebViewConfiguration.make(schemeHandler: schemeHandler))
        webView.appearance = NSAppearance(named: .aqua)
        webView.allowsLinkPreview = false
        // WebKit lays out and paints only web views that are in a window.
        let window: NSWindow = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: frame.width, height: frame.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        let navigationGuard: NavigationGuard = NavigationGuard()
        webView.navigationDelegate = navigationGuard
        let run: Run = Run(webView: webView, window: window, schemeHandler: schemeHandler, navigationGuard: navigationGuard)
        let key: ObjectIdentifier = ObjectIdentifier(run)
        running[key] = run
        defer {
            webView.navigationDelegate = nil
            webView.stopLoading()
            window.contentView = nil
            running[key] = nil
        }
        guard await run.load(job.html, timeout: Self.loadTimeout) else {
            return false
        }
        let operation: NSPrintOperation = webView.printOperation(with: info)
        operation.jobTitle = job.title
        operation.view?.frame = frame
        switch destination {
        case .dialog:
            operation.showsPrintPanel = true
            operation.showsProgressPanel = true
            operation.printPanel.options.formUnion([.showsPaperSize, .showsOrientation, .showsScaling])
        case .file:
            operation.showsPrintPanel = false
            operation.showsProgressPanel = false
        }
        // The dialog is a sheet on the window the person is in, else on any
        // window they can see; with none at all (a test) the web view's own
        // window carries the operation.
        let host: NSWindow = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible } ?? window
        return await run.runOperation(operation, on: host)
    }

    /// One print in progress: its web view and the callbacks WebKit and
    /// AppKit answer through.
    @MainActor
    private final class Run: NSObject {
        /// The web view holding the page.
        let webView: WKWebView
        /// The off-screen window the web view lives in.
        let window: NSWindow
        /// Serves the inline images; kept alive for the web view.
        let schemeHandler: CIDSchemeHandler
        /// Cancels every navigation but the page's own load.
        let navigationGuard: NavigationGuard
        /// Answered when the print operation ends.
        private var finished: CheckedContinuation<Bool, Never>?

        /// Create a run.
        ///
        /// - Parameters:
        ///   - webView: The web view.
        ///   - window: Its window.
        ///   - schemeHandler: The inline image handler.
        ///   - navigationGuard: The navigation delegate.
        init(webView: WKWebView, window: NSWindow, schemeHandler: CIDSchemeHandler, navigationGuard: NavigationGuard) {
            self.webView = webView
            self.window = window
            self.schemeHandler = schemeHandler
            self.navigationGuard = navigationGuard
        }

        /// Load the page and wait until it and its images finished.
        ///
        /// - Parameters:
        ///   - html: The page.
        ///   - timeout: How long to wait.
        /// - Returns: `false` when the page did not finish in time.
        func load(_ html: String, timeout: Duration) async -> Bool {
            var loaded: Bool = false
            navigationGuard.onFinish = { _ in loaded = true }
            navigationGuard.expectInitialLoad()
            webView.loadHTMLString(html, baseURL: nil)
            let deadline: ContinuousClock.Instant = ContinuousClock.now + timeout
            while !loaded {
                if ContinuousClock.now >= deadline {
                    return false
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return true
        }

        /// Run a print operation and wait for it to end.
        ///
        /// - Parameters:
        ///   - operation: The operation.
        ///   - host: The window its dialog is a sheet on.
        /// - Returns: `false` when the operation failed; a cancelled dialog is `true`.
        func runOperation(_ operation: NSPrintOperation, on host: NSWindow) async -> Bool {
            let showsPanel: Bool = operation.showsPrintPanel
            let succeeded: Bool = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                finished = continuation
                operation.runModal(
                    for: host, delegate: self, didRun: #selector(Run.printOperationDidRun(_:success:contextInfo:)),
                    contextInfo: nil)
            }
            // With the dialog, "not successful" is the person's Cancel.
            return showsPanel ? true : succeeded
        }

        /// AppKit's answer when the operation ended.
        ///
        /// - Parameters:
        ///   - operation: The operation.
        ///   - success: Whether it printed.
        ///   - contextInfo: Unused.
        @objc func printOperationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
            finished?.resume(returning: success)
            finished = nil
        }
    }
}
