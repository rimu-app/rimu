import Foundation
import RimuCore
import RimuUI

/// The search for an address's servers of the in-memory `MailService`:
/// scripted answers per domain, an answer that waits until a test lets it
/// go, and a record of the addresses asked about. No network. Calls are not
/// added to the fake's call log.
final class FakeServerSearchStore: @unchecked Sendable {
    /// Guards all mutable state.
    private let lock: NSLock = NSLock()
    /// The scripted answers by domain (lower case).
    private var answers: [String: FoundServers] = [:]
    /// The addresses asked about, in order.
    private var asked: [String] = []
    /// How many calls ran on the main thread.
    private var mainThread: Int = 0
    /// Whether answers wait for `release()`.
    private var isHeld: Bool = false
    /// The calls that wait for `release()`.
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// Script the answer for a domain.
    ///
    /// - Parameters:
    ///   - found: The answer.
    ///   - domain: The domain, lower case.
    func set(_ found: FoundServers, for domain: String) {
        lock.withLock { answers[domain] = found }
    }

    /// The addresses asked about, in order.
    var addresses: [String] {
        lock.withLock { asked }
    }

    /// How many calls ran on the main thread.
    var mainThreadCalls: Int {
        lock.withLock { mainThread }
    }

    /// Let the next answers wait until `release()`.
    func hold() {
        lock.withLock { isHeld = true }
    }

    /// Give the answers that wait, and the later ones at once.
    func release() {
        let released: [CheckedContinuation<Void, Never>] = lock.withLock {
            isHeld = false
            defer { waiting = [] }
            return waiting
        }
        released.forEach { $0.resume() }
    }

    /// Note a call.
    ///
    /// - Parameter email: The address asked about.
    /// - Returns: The scripted answer for its domain, if any.
    func ask(_ email: String) -> FoundServers? {
        lock.withLock {
            asked.append(email)
            if Thread.isMainThread {
                mainThread += 1
            }
            return answers[email.split(separator: "@").last.map { $0.lowercased() } ?? ""]
        }
    }

    /// Wait for `release()` while answers are held.
    func waitWhileHeld() async {
        await withCheckedContinuation { continuation in
            let goesOn: Bool = lock.withLock {
                if isHeld {
                    waiting.append(continuation)
                }
                return !isHeld
            }
            if goesOn {
                continuation.resume()
            }
        }
    }
}

extension FakeMailService {
    /// See `MailService.findServers(email:)`; fake, no lookup.
    ///
    /// - Parameter email: The address.
    /// - Returns: The scripted answer for its domain; else, as the core
    ///   answers without a lookup, a known provider's servers or the guess.
    func findServers(email: String) async -> FoundServers {
        let scripted: FoundServers? = serverSearches.ask(email)
        await serverSearches.waitWhileHeld()
        if let scripted {
            return scripted
        }
        let known: Set<String> = ["gmail.com", "outlook.com", "hotmail.com", "live.com", "msn.com"]
        let domain: String = email.split(separator: "@").last.map { $0.lowercased() } ?? ""
        return FoundServers(
            servers: Self.guess(for: email), username: "", source: known.contains(domain) ? .knownProvider : .guess,
            outsideDomain: false)
    }

    /// Script the domains whose mail Google hosts, for both ways to ask.
    ///
    /// - Parameter domains: The domains, lower case.
    func setGoogleHostedDomains(_ domains: Set<String>) {
        setGoogleMailDomains(domains)
        for domain in domains {
            serverSearches.set(
                FoundServers(servers: Self.googleServerInfo, username: "", source: .googleHosted, outsideDomain: true),
                for: domain)
        }
    }

    /// Script the domains whose mail Microsoft hosts.
    ///
    /// - Parameter domains: The domains, lower case.
    func setMicrosoftHostedDomains(_ domains: Set<String>) {
        for domain in domains {
            serverSearches.set(
                FoundServers(servers: Self.outlookServerInfo, username: "", source: .microsoftHosted, outsideDomain: true),
                for: domain)
        }
    }
}
