import Foundation
import RimuCore

/// The search for the servers of the address typed in the "Other IMAP
/// account" form.
struct ServerSearch: Equatable {
    /// How far the search is.
    enum Stage: Equatable {
        /// The address has to rest first (`OnboardingModel.hostingDelay`).
        case waiting
        /// The core is looking (up to five seconds).
        case asking
        /// The answer came. The flag says whether it holds for every address
        /// of the domain: it named no user name of its own.
        case answered(forWholeDomain: Bool)
    }

    /// The address, trimmed.
    let address: String
    /// Its domain, lower case.
    let domain: String
    /// How far the search is.
    var stage: Stage = .waiting
    /// Whether the form holds the servers found for the domain, which the
    /// guess then does not replace.
    var hasFilledServers: Bool = false
}

/// Finding the servers of a new account (`findServers`): the core asks the
/// domain what its servers are, and the answer fills in the form.
///
/// What is found is a proposal, and may name anybody's servers. So it only
/// fills fields the user sees beside the password, and nothing is sent
/// before that: Connect and "Continue with Microsoft" are off while an
/// answer may still change the servers (`isWaitingForServers`), and they
/// use exactly what the fields hold.
extension OnboardingModel {
    /// Whether the servers in the form may still be replaced by the ones
    /// being looked up. Not when the user typed servers: those are kept.
    public var isWaitingForServers: Bool {
        guard step == .form, !usesGmailGuide, !serversEdited, let serverSearch else {
            return false
        }
        switch serverSearch.stage {
        case .waiting, .asking:
            return true
        case .answered:
            return false
        }
    }

    /// Look the typed address up in the "Other IMAP account" form, once it
    /// is complete and has rested. A search for an earlier address is
    /// cancelled and its answer dropped. Another address of a domain already
    /// answered keeps the servers, and is asked about only when the answer
    /// came with a user name, which may depend on the address.
    ///
    /// - Parameter delay: How long the address must stay unchanged first.
    func updateServerSearch(after delay: Duration) {
        let address: String = FormText.used(email)
        let isLookedUp: Bool
        switch provider {
        case .gmail, .outlook:
            isLookedUp = false
        case .other:
            isLookedUp = step == .form && looksUp
        }
        guard isLookedUp, AddressList.isValid(address), let domain = address.split(separator: "@").last?.lowercased() else {
            cancelServerSearch()
            googleHosted = false
            return
        }
        guard address != serverSearch?.address else {
            return
        }
        var search: ServerSearch = ServerSearch(address: address, domain: domain)
        if let earlier = serverSearch, earlier.domain == domain {
            search.hasFilledServers = earlier.hasFilledServers
            if earlier.stage == .answered(forWholeDomain: true) {
                search.stage = earlier.stage
                serverSearch = search
                return
            }
        } else {
            googleHosted = false
        }
        start(search, after: delay)
    }

    /// The cursor left the address field: do not wait for the address to
    /// rest any longer.
    func addressLeft() {
        guard let serverSearch, serverSearch.stage == .waiting else {
            return
        }
        start(serverSearch, after: .zero)
    }

    /// Forget the search; a late answer is dropped.
    func cancelServerSearch() {
        hostingTask?.cancel()
        hostingTask = nil
        serverSearch = nil
    }

    /// Ask the core, off the main thread, and fill in the answer.
    ///
    /// - Parameters:
    ///   - search: The search.
    ///   - delay: How long to wait first.
    private func start(_ search: ServerSearch, after delay: Duration) {
        hostingTask?.cancel()
        serverSearch = search
        let service: MailService = mailService
        let address: String = search.address
        hostingTask = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else {
                return
            }
            self?.serverSearch?.stage = .asking
            let found: FoundServers = await service.findServers(email: address)
            guard !Task.isCancelled, let self, self.serverSearch?.address == address else {
                return
            }
            self.show(found)
        }
    }

    /// Put what was found into the form: the servers, unless the user typed
    /// some, and with them the user name, unless the user typed one.
    ///
    /// - Parameter found: The answer for the address in the form.
    func show(_ found: FoundServers) {
        serverSearch?.stage = .answered(forWholeDomain: found.username.isEmpty)
        googleHosted = Self.isGoogles(found)
        guard !serversEdited else {
            return
        }
        // A guess still under way must not replace the answer.
        guessTask?.cancel()
        fill(found.servers)
        serverSearch?.hasFilledServers = true
        fillUsername(found.username)
    }

    /// Whether the mail is Google's, which takes only an app password. What
    /// is Microsoft's needs no flag: the form offers Microsoft's sign-in
    /// for its IMAP host (`usesMicrosoftSignIn`).
    ///
    /// - Parameter found: The answer.
    /// - Returns: `true` when Google hosts the domain or its servers are Google's.
    private static func isGoogles(_ found: FoundServers) -> Bool {
        switch found.source {
        case .googleHosted:
            return true
        case .knownProvider, .mailDomain, .serviceRecords, .providerDatabase, .mailExchange:
            return GmailSetup.isGoogleHost(found.servers.imapHost)
        case .microsoftHosted, .guess:
            return false
        }
    }
}
