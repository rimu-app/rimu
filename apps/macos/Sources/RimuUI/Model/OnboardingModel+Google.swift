import AppKit
import Foundation
import RimuCore

/// Opens URLs for the core (Google and Microsoft sign-in); called on a background thread.
public final class BrowserURLOpener: UrlOpener, @unchecked Sendable {
    /// Opens one URL.
    private let open: @Sendable (String) -> Void

    /// Create an opener.
    ///
    /// - Parameter open: Opens a URL; defaults to the default browser.
    public init(open: @escaping @Sendable (String) -> Void = BrowserURLOpener.openInBrowser) {
        self.open = open
    }

    /// Open a URL (called by the core on a background thread).
    ///
    /// - Parameter url: The URL.
    public func openUrl(url: String) {
        open(url)
    }

    /// Open a URL in the default browser, on the main thread.
    ///
    /// - Parameter url: The URL; anything that is not an `https` URL is ignored.
    @Sendable
    public static func openInBrowser(_ url: String) {
        guard let parsed = URL(string: url), parsed.scheme?.lowercased() == "https" else {
            return
        }
        DispatchQueue.main.async {
            NSWorkspace.shared.open(parsed)
        }
    }
}

/// Signing in with Google: the browser step, cancelling, and handing the
/// refresh token to the shared check → Keychain → add sequence.
extension OnboardingModel {
    /// Why "Continue with Google" is not possible yet, if it is not.
    public var googleBlocker: String? {
        AddressList.isValid(email.trimmingCharacters(in: .whitespaces)) ? nil : "Enter your Gmail address."
    }

    /// Sign in with Google in the browser (off the main thread), then check,
    /// store and add the account like the password path, with the refresh
    /// token as the secret. A cancelled attempt's late result is ignored.
    ///
    /// - Returns: The account id on success.
    @discardableResult
    public func continueWithGoogle() async -> Int64? {
        guard !isBusy, googleBlocker == nil else {
            return nil
        }
        let service: MailService = mailService
        let opener: UrlOpener = self.opener
        let hint: String = email.trimmingCharacters(in: .whitespaces)
        guard let token = await browserSignIn(auth: .google, { try service.signInWithGoogle(loginHint: hint, opener: opener) })
        else {
            return nil
        }
        // Every Google sign-in account uses Gmail's servers, Workspace domains included.
        let servers: ServerInfo = await Background.value { service.googleServers() }
        return await finish(secret: token, auth: .google, servers: servers)
    }

    /// Run a provider's browser sign-in off the main thread while the phase
    /// is `waitingForBrowser`. A failure becomes the phase; the result of an
    /// attempt that was cancelled (or superseded) meanwhile is dropped.
    ///
    /// - Parameters:
    ///   - auth: The sign-in method, for wording a failure.
    ///   - signIn: The blocking bridge call that returns the refresh token.
    /// - Returns: The refresh token, or `nil` when the attempt failed or was cancelled.
    func browserSignIn(auth: AuthMethod, _ signIn: @escaping @Sendable () throws -> String) async -> String? {
        let attempt: UUID = UUID()
        signInAttempt = attempt
        phase = .waitingForBrowser
        let outcome: Result<String, Error> = await Self.run(signIn)
        guard signInAttempt == attempt else {
            return nil
        }
        signInAttempt = nil
        switch outcome {
        case .success(let token):
            return token
        case .failure(let error):
            phase = .failed(OnboardingError.classify(error, auth: auth))
            return nil
        }
    }

    /// Abandon the browser step: the UI returns to editing at once; the
    /// blocked bridge call times out in the background and its result is ignored.
    public func cancelGoogleSignIn() {
        cancelBrowserSignIn()
    }

    /// Abandon a running browser sign-in, Google's or Microsoft's; nothing
    /// happens when none runs.
    func cancelBrowserSignIn() {
        guard signInAttempt != nil else {
            return
        }
        signInAttempt = nil
        phase = .editing
    }

    /// Run blocking work off the main thread and capture its outcome.
    ///
    /// - Parameter work: The work.
    /// - Returns: Its result or error.
    private static func run(_ work: @escaping @Sendable () throws -> String) async -> Result<String, Error> {
        do {
            return .success(try await Background.run(work))
        } catch {
            return .failure(error)
        }
    }
}

/// An opener that opens nothing (tests and the inert environment).
public final class NoURLOpener: UrlOpener, @unchecked Sendable {
    /// Create the opener.
    public init() {}

    /// Ignore the URL.
    ///
    /// - Parameter url: Unused.
    public func openUrl(url: String) {}
}
