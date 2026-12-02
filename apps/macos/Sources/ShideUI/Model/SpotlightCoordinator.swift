import Foundation
import ShideCore

/// Keeps the system's search index (Spotlight) in step with the mail store.
///
/// The core says which messages to add and which to drop; this class moves
/// them into the index in batches and reports back, so a crash only repeats
/// work. `schedule()` is cheap and is called after anything that may have
/// changed mail; calls while a pass runs are folded into one more pass.
///
/// The index and the store share a token. When they differ (the index was
/// lost, the data directory replaced), the index is emptied and every
/// message is fed again. When the preference is off, the index is emptied
/// and the store's books are cleared.
@MainActor
public final class SpotlightCoordinator {
    /// Messages handed to the index per batch.
    public static let batchSize: UInt32 = 100
    /// Ids removed from the index per batch.
    public static let removalBatchSize: UInt32 = 1000

    /// The mail core.
    private let service: MailService
    /// The system index; `nil` when this process leaves it alone.
    private let index: SystemSearchIndex?
    /// The preference.
    private let settings: GeneralSettings
    /// Makes a new token.
    private let makeToken: @Sendable () -> String
    /// The running pass, if any.
    private var task: Task<Void, Never>?
    /// Whether something changed since the running pass started.
    private var isDirty: Bool = false
    /// The token shared by index and store, once checked in this run.
    private var token: String?
    /// Whether the index was emptied in this run after the preference went off.
    private var isCleared: Bool = false

    /// Create a coordinator.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - index: The system index, or `nil` to do nothing.
    ///   - settings: The preference.
    ///   - makeToken: Makes a new token (a UUID unless a test says otherwise).
    public init(
        service: MailService,
        index: SystemSearchIndex?,
        settings: GeneralSettings,
        makeToken: @escaping @Sendable () -> String = { UUID().uuidString }
    ) {
        self.service = service
        self.index = index
        self.settings = settings
        self.makeToken = makeToken
    }

    /// Bring the index up to date soon: at launch, after a sync, an action,
    /// an account removal or a change of the preference.
    public func schedule() {
        guard index != nil else {
            return
        }
        isDirty = true
        guard task == nil else {
            return
        }
        task = Task { @MainActor [weak self] in
            while let self, self.isDirty {
                self.isDirty = false
                await self.pass()
            }
            self?.task = nil
        }
    }

    /// Wait until no pass is running or pending (tests).
    public func waitUntilIdle() async {
        while let task {
            await task.value
        }
    }

    /// One pass: settle the state for the preference, then drain removals
    /// and additions. A failure ends the pass; the next `schedule()` retries.
    private func pass() async {
        guard let index else {
            return
        }
        do {
            guard settings.showsMailInSpotlight else {
                try await clear(index)
                return
            }
            isCleared = false
            let token: String = try await sharedToken(index)
            try await drainRemovals(index)
            try await drainAdditions(index, token: token)
        } catch {
            // The books stay as they are, so the next pass repeats what failed.
        }
    }

    /// With the preference off: empty the index and clear the store's books,
    /// once per run (and after a launch that finds books left over).
    ///
    /// - Parameter index: The system index.
    private func clear(_ index: SystemSearchIndex) async throws {
        token = nil
        guard !isCleared else {
            return
        }
        let service: MailService = self.service
        if try await Self.background({ try service.systemSearchToken() }) != nil {
            try await index.removeAll()
            try await Self.background { try service.resetSystemSearch(token: nil) }
        }
        isCleared = true
    }

    /// The token index and store agree on; when they do not, the index is
    /// emptied and the store starts over with a new token.
    ///
    /// - Parameter index: The system index.
    /// - Returns: The token.
    private func sharedToken(_ index: SystemSearchIndex) async throws -> String {
        if let token {
            return token
        }
        let service: MailService = self.service
        let stored: String? = try await Self.background { try service.systemSearchToken() }
        if let stored, try await index.clientState() == stored {
            token = stored
            return stored
        }
        let fresh: String = makeToken()
        try await index.removeAll()
        try await Self.background { try service.resetSystemSearch(token: fresh) }
        token = fresh
        return fresh
    }

    /// Drop from the index what the core says must go.
    ///
    /// - Parameter index: The system index.
    private func drainRemovals(_ index: SystemSearchIndex) async throws {
        let service: MailService = self.service
        let limit: UInt32 = Self.removalBatchSize
        while settings.showsMailInSpotlight {
            let ids: [UInt64] = try await Self.background { try service.systemSearchRemoved(limit: limit) }
            guard !ids.isEmpty else {
                return
            }
            try await index.remove(messageIDs: ids)
            try await Self.background { try service.forgetSystemSearchRemoved(messageIds: ids) }
        }
    }

    /// Hand the index what the core says is waiting, newest first.
    ///
    /// - Parameters:
    ///   - index: The system index.
    ///   - token: The shared token, stored with every batch.
    private func drainAdditions(_ index: SystemSearchIndex, token: String) async throws {
        let service: MailService = self.service
        let limit: UInt32 = Self.batchSize
        while settings.showsMailInSpotlight {
            let batch: [SystemSearchMessage] = try await Self.background { try service.systemSearchBatch(limit: limit) }
            guard !batch.isEmpty else {
                return
            }
            try await index.index(batch, clientState: token)
            let ids: [UInt64] = batch.map(\.id)
            try await Self.background { try service.markSystemSearchListed(messageIds: ids) }
        }
    }

    /// Run a blocking bridge call at utility priority: the feed is
    /// background work and must not compete with what the user is doing.
    ///
    /// - Parameter work: The call.
    /// - Returns: What it returned.
    /// - Throws: What it threw.
    private static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}
