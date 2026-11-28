import AppKit
import Foundation
import ShideCore

/// Opens URLs for the core (Google sign-in); called on a background thread.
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
        let attempt: UUID = UUID()
        signInAttempt = attempt
        phase = .waitingForBrowser
        let service: MailService = mailService
        let opener: UrlOpener = self.opener
        let hint: String = email.trimmingCharacters(in: .whitespaces)
        let outcome: Result<String, Error> = await Self.run {
            try service.signInWithGoogle(loginHint: hint, opener: opener)
        }
        guard signInAttempt == attempt else {
            // Cancelled (or superseded) while the browser step ran: drop the result.
            return nil
        }
        signInAttempt = nil
        let token: String
        switch outcome {
        case .success(let value):
            token = value
        case .failure(let error):
            phase = .failed(OnboardingError.classify(error, auth: .google))
            return nil
        }
        let address: String = hint
        let servers: ServerInfo? = try? await Background.run { service.guessServers(email: address) }
        guard let servers else {
            phase = .failed(.other("Could not find Gmail's servers."))
            return nil
        }
        return await finish(secret: token, auth: .google, servers: servers)
    }

    /// Abandon the browser step: the UI returns to editing at once; the
    /// blocked bridge call times out in the background and its result is ignored.
    public func cancelGoogleSignIn() {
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
