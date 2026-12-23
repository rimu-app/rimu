import CoreSpotlight
import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// A system search index kept in memory.
actor FakeSystemSearchIndex: SystemSearchIndex {
    /// The indexed messages by id.
    private(set) var entries: [UInt64: SystemSearchMessage] = [:]
    /// The stored token.
    private(set) var token: String?
    /// How many times everything was removed.
    private(set) var wipes: Int = 0
    /// The sizes of the indexed batches, in order.
    private(set) var batchSizes: [Int] = []
    /// Whether the next `index` call fails (once).
    private var failsNextIndex: Bool = false

    /// Create an index.
    ///
    /// - Parameters:
    ///   - ids: Messages already in it.
    ///   - token: Its stored token.
    init(ids: [UInt64] = [], token: String? = nil) {
        self.token = token
        for id in ids {
            entries[id] = FakeMailService.systemSearchMessage(id)
        }
    }

    /// Make the next `index` call throw.
    func failNextIndex() {
        failsNextIndex = true
    }

    /// The indexed ids, sorted.
    var ids: [UInt64] {
        entries.keys.sorted()
    }

    /// See `SystemSearchIndex.clientState()`.
    func clientState() async throws -> String? {
        token
    }

    /// See `SystemSearchIndex.index(_:clientState:)`.
    func index(_ messages: [SystemSearchMessage], clientState: String) async throws {
        if failsNextIndex {
            failsNextIndex = false
            throw RimuError.Storage(message: "index unavailable")
        }
        for message in messages {
            entries[message.id] = message
        }
        batchSizes.append(messages.count)
        token = clientState
    }

    /// See `SystemSearchIndex.remove(messageIDs:)`.
    func remove(messageIDs: [UInt64]) async throws {
        for id in messageIDs {
            entries[id] = nil
        }
    }

    /// See `SystemSearchIndex.removeAll()`. The token stays, as in Core Spotlight.
    func removeAll() async throws {
        entries = [:]
        wipes += 1
    }
}

/// Spotlight: identifiers, what an item says, when the app feeds the index,
/// the feed itself, the preference and opening a picked result.
@MainActor
final class SpotlightTests: XCTestCase {
    /// A coordinator over a fake service and index.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - index: The system index.
    ///   - preferences: Where the preference lives.
    /// - Returns: The coordinator and its settings.
    private func makeCoordinator(
        _ service: FakeMailService, _ index: FakeSystemSearchIndex, preferences: MemoryPreferences = MemoryPreferences()
    ) -> (SpotlightCoordinator, GeneralSettings) {
        let settings: GeneralSettings = GeneralSettings(store: preferences)
        let tokens: TokenSource = TokenSource()
        let coordinator: SpotlightCoordinator = SpotlightCoordinator(
            service: service, index: index, settings: settings, makeToken: { tokens.next() })
        return (coordinator, settings)
    }

    // MARK: Identifiers and items

    /// Identifiers round-trip and nothing else parses.
    func testIdentifiers() {
        XCTAssertEqual(SystemSearchIdentifier.make(messageID: 42), "message/42")
        XCTAssertEqual(SystemSearchIdentifier.messageID(from: "message/42"), 42)
        XCTAssertNil(SystemSearchIdentifier.messageID(from: "message/"))
        XCTAssertNil(SystemSearchIdentifier.messageID(from: "message/-1"))
        XCTAssertNil(SystemSearchIdentifier.messageID(from: "thread/42"))
        XCTAssertNil(SystemSearchIdentifier.messageID(from: "42"))
    }

    /// An item is an e-mail message with subject, people, date, account and
    /// text, and never expires.
    func testItemAttributes() {
        let message: SystemSearchMessage = SystemSearchMessage(
            id: 7, threadId: 3, account: "me@example.com", date: 1_700_000_000, subject: "Invoice",
            from: [Person(name: "Anna", email: "anna@example.com")],
            recipients: [Person(name: nil, email: "me@example.com"), Person(name: "", email: "bo@example.com")],
            preview: "Please pay", text: "Please pay the invoice.")
        let item: CSSearchableItem = SpotlightIndex.item(for: message)
        XCTAssertEqual(item.uniqueIdentifier, "message/7")
        XCTAssertEqual(item.domainIdentifier, "mail")
        XCTAssertEqual(item.expirationDate, .distantFuture)
        let attributes: CSSearchableItemAttributeSet = item.attributeSet
        XCTAssertEqual(attributes.contentType, UTType.emailMessage.identifier)
        XCTAssertEqual(attributes.title, "Invoice")
        XCTAssertEqual(attributes.subject, "Invoice")
        XCTAssertEqual(attributes.authorNames, ["Anna"])
        XCTAssertEqual(attributes.authorEmailAddresses, ["anna@example.com"])
        XCTAssertEqual(attributes.recipientNames, ["me@example.com", "bo@example.com"], "the address stands in for a missing name")
        XCTAssertEqual(attributes.recipientEmailAddresses, ["me@example.com", "bo@example.com"])
        XCTAssertEqual(attributes.accountHandles, ["me@example.com"])
        XCTAssertEqual(attributes.contentCreationDate, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(attributes.contentDescription, "Please pay")
        XCTAssertEqual(attributes.textContent, "Please pay the invoice.")
    }

    /// Only the packaged app on its own data directory feeds Spotlight,
    /// unless `RIMU_SPOTLIGHT=1` says otherwise.
    func testWhichProcessesFeedSpotlight() {
        XCTAssertTrue(SpotlightIndex.wants(environment: [:], bundleIdentifier: "app.rimu.mail"))
        XCTAssertFalse(SpotlightIndex.wants(environment: [:], bundleIdentifier: nil), "swift run has no bundle")
        XCTAssertFalse(SpotlightIndex.wants(environment: ["RIMU_DATA": "/tmp/copy"], bundleIdentifier: "app.rimu.mail"))
        XCTAssertTrue(SpotlightIndex.wants(environment: ["RIMU_DATA": ""], bundleIdentifier: "app.rimu.mail"))
        XCTAssertTrue(
            SpotlightIndex.wants(
                environment: ["RIMU_DATA": "/tmp/copy", "RIMU_SPOTLIGHT": "1"], bundleIdentifier: "app.rimu.mail"))
        XCTAssertFalse(SpotlightIndex.wants(environment: ["RIMU_SPOTLIGHT": "1"], bundleIdentifier: nil))
        XCTAssertNil(SpotlightIndex.makeIfWanted(environment: [:], bundleIdentifier: "app.rimu.mail", isAvailable: { false }))
    }

    // MARK: The feed

    /// A first run empties the index, stores a new token on both sides and
    /// feeds every message in batches.
    func testFirstRunFeedsEverythingInBatches() async {
        let service: FakeMailService = FakeMailService()
        service.setSystemSearch(ids: Array(1...250))
        let index: FakeSystemSearchIndex = FakeSystemSearchIndex(ids: [900], token: "old")
        let (coordinator, _) = makeCoordinator(service, index)

        coordinator.schedule()
        await coordinator.waitUntilIdle()

        let ids: [UInt64] = await index.ids
        XCTAssertEqual(ids, Array(1...250), "the stale entry is gone, every message is in")
        let sizes: [Int] = await index.batchSizes
        XCTAssertEqual(sizes, [100, 100, 50])
        let token: String? = await index.token
        XCTAssertEqual(token, "token-1")
        XCTAssertEqual(service.mainThreadCalls, 0, "the feed's bridge calls stay off the main thread")
        XCTAssertEqual(try service.systemSearchToken(), "token-1")
        XCTAssertEqual(service.systemSearchListed, Array(1...250))
    }

    /// With matching tokens nothing is emptied: only new mail is added and
    /// noted removals are dropped.
    func testLaterRunsAddNewMailAndDropRemovedMail() async {
        let service: FakeMailService = FakeMailService()
        service.setSystemSearch(ids: [4, 3, 2, 1], listed: [1, 2, 3], token: "t")
        service.removeFromSystemSearch([2])
        let index: FakeSystemSearchIndex = FakeSystemSearchIndex(ids: [1, 2, 3], token: "t")
        let (coordinator, _) = makeCoordinator(service, index)

        coordinator.schedule()
        await coordinator.waitUntilIdle()

        let wipes: Int = await index.wipes
        XCTAssertEqual(wipes, 0)
        let ids: [UInt64] = await index.ids
        XCTAssertEqual(ids, [1, 3, 4])
        XCTAssertEqual(service.systemSearchPendingRemovals, [])
        XCTAssertEqual(service.systemSearchListed, [1, 3, 4])

        // Mail deleted later (a sync, an account removal) goes on the next pass.
        service.removeFromSystemSearch([1, 3])
        coordinator.schedule()
        await coordinator.waitUntilIdle()
        let later: [UInt64] = await index.ids
        XCTAssertEqual(later, [4])
    }

    /// A lost index (no token) or a replaced store (another token) starts over.
    func testMismatchedTokensStartOver() async {
        let service: FakeMailService = FakeMailService()
        service.setSystemSearch(ids: [2, 1], listed: [1, 2], token: "t")
        let lost: FakeSystemSearchIndex = FakeSystemSearchIndex()
        let (coordinator, _) = makeCoordinator(service, lost)
        coordinator.schedule()
        await coordinator.waitUntilIdle()
        let ids: [UInt64] = await lost.ids
        XCTAssertEqual(ids, [1, 2], "fed again although the store had them marked")
        XCTAssertEqual(try service.systemSearchToken(), "token-1")
    }

    /// A failed batch leaves the books alone; the next pass finishes the job.
    func testAFailedPassIsRepeated() async {
        let service: FakeMailService = FakeMailService()
        service.setSystemSearch(ids: [2, 1], token: "t")
        let index: FakeSystemSearchIndex = FakeSystemSearchIndex(token: "t")
        await index.failNextIndex()
        let (coordinator, _) = makeCoordinator(service, index)

        coordinator.schedule()
        await coordinator.waitUntilIdle()
        XCTAssertEqual(service.systemSearchListed, [], "nothing is marked when the index refused")

        coordinator.schedule()
        await coordinator.waitUntilIdle()
        XCTAssertEqual(service.systemSearchListed, [1, 2])

        service.setSystemSearch(ids: [3, 2, 1], listed: [1, 2], token: "t")
        service.failNextSystemSearchBatch(RimuError.Storage(message: "busy"))
        coordinator.schedule()
        await coordinator.waitUntilIdle()
        coordinator.schedule()
        await coordinator.waitUntilIdle()
        let ids: [UInt64] = await index.ids
        XCTAssertEqual(ids, [1, 2, 3])
    }

    /// Without an index (tests, `swift run`, development data) nothing is called.
    func testNoIndexMeansNoWork() async {
        let service: FakeMailService = FakeMailService()
        service.setSystemSearch(ids: [1])
        let coordinator: SpotlightCoordinator = SpotlightCoordinator(
            service: service, index: nil, settings: GeneralSettings(store: MemoryPreferences()))
        coordinator.schedule()
        await coordinator.waitUntilIdle()
        XCTAssertEqual(service.calls, [])
    }

    // MARK: The preference

    /// On by default and remembered.
    func testPreferenceDefaultsOnAndPersists() {
        let preferences: MemoryPreferences = MemoryPreferences()
        let settings: GeneralSettings = GeneralSettings(store: preferences)
        XCTAssertTrue(settings.showsMailInSpotlight)
        settings.showsMailInSpotlight = false
        XCTAssertFalse(GeneralSettings(store: preferences).showsMailInSpotlight)
    }

    /// Turning it off empties the index and clears the store's books;
    /// turning it on feeds everything again.
    func testTurningOffRemovesEverythingAndOnFeedsAgain() async {
        let service: FakeMailService = FakeMailService()
        service.setSystemSearch(ids: [2, 1])
        let index: FakeSystemSearchIndex = FakeSystemSearchIndex()
        let (coordinator, settings) = makeCoordinator(service, index)
        coordinator.schedule()
        await coordinator.waitUntilIdle()

        settings.showsMailInSpotlight = false
        coordinator.schedule()
        await coordinator.waitUntilIdle()
        var ids: [UInt64] = await index.ids
        XCTAssertEqual(ids, [])
        XCTAssertNil(try service.systemSearchToken())
        XCTAssertEqual(service.systemSearchListed, [])

        // While off, later changes cost nothing.
        let callsWhenOff: Int = service.calls.count
        coordinator.schedule()
        await coordinator.waitUntilIdle()
        XCTAssertEqual(service.calls.count, callsWhenOff)

        settings.showsMailInSpotlight = true
        coordinator.schedule()
        await coordinator.waitUntilIdle()
        ids = await index.ids
        XCTAssertEqual(ids, [1, 2])
        XCTAssertEqual(try service.systemSearchToken(), "token-2")
    }

    /// A launch with the preference off and books left over (the app quit
    /// before it could clean up) empties the index.
    func testLaunchWithThePreferenceOffCleansUpLeftovers() async {
        let preferences: MemoryPreferences = MemoryPreferences()
        GeneralSettings(store: preferences).showsMailInSpotlight = false
        let service: FakeMailService = FakeMailService()
        service.setSystemSearch(ids: [1], listed: [1], token: "t")
        let index: FakeSystemSearchIndex = FakeSystemSearchIndex(ids: [1], token: "t")
        let (coordinator, _) = makeCoordinator(service, index, preferences: preferences)
        coordinator.schedule()
        await coordinator.waitUntilIdle()
        let ids: [UInt64] = await index.ids
        XCTAssertEqual(ids, [])
        XCTAssertNil(try service.systemSearchToken())
    }

    // MARK: The app model

    /// A model over a fake with one conversation (1, 2, 3 in thread 1) and message 4.
    ///
    /// - Parameter index: The system index.
    /// - Returns: The service and the model, loaded.
    private func makeModel(index: FakeSystemSearchIndex? = nil) async -> (FakeMailService, AppModel, ActivationCounter) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com", displayName: "Work")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMailbox(id: 11, accountID: 1, name: "Archive", kind: .archive)
        service.addMessages([4, 1], to: 10)
        service.addMessages([9], to: 11, read: true)
        let counter: ActivationCounter = ActivationCounter()
        let environment: AppEnvironment = AppEnvironment(
            preferences: MemoryPreferences(), dock: NoDockBadge(), notifications: NoNotifications(),
            isAppActive: { false }, activateApp: { counter.count += 1 }, systemSearch: index)
        let model: AppModel = AppModel(
            service: service,
            secrets: SecretStore(dataDirectory: FileManager.default.temporaryDirectory, keychain: { _, _ in "pw" }),
            searchDebounce: .zero, environment: environment)
        await model.loadInitialState()
        return (service, model, counter)
    }

    /// A picked result opens its conversation in a mail tab with the message
    /// expanded and read, wherever the message lives; picking it again shows
    /// the same tab.
    func testPickedResultOpensItsConversationInATab() async throws {
        let (service, model, counter) = await makeModel()
        await model.openSpotlightItem("message/9")

        let tab: MailTab = try XCTUnwrap(model.tabs.active)
        XCTAssertEqual(counter.count, 1, "the app comes forward")
        XCTAssertEqual(tab.reader.state.row?.id, 9)
        XCTAssertEqual(tab.reader.state.row?.mailboxId, 11, "an archived message opens too")
        XCTAssertEqual(tab.reader.state.messages.filter(\.isExpanded).map(\.id), [9])
        XCTAssertNil(model.notice)

        await model.openSpotlightItem("message/4")
        XCTAssertEqual(model.tabs.tabs.count, 2)
        XCTAssertEqual(service.message(4)?.isRead, true)
        await model.openSpotlightItem("message/9")
        XCTAssertEqual(model.tabs.tabs.count, 2)
        XCTAssertTrue(model.tabs.active === tab)
    }

    /// A result whose message is gone says so; anything else is ignored.
    func testStaleAndForeignResults() async {
        let (_, model, counter) = await makeModel()
        await model.openSpotlightItem("message/777")
        XCTAssertEqual(model.notice, AppModel.spotlightMessageGone)
        XCTAssertTrue(model.tabs.tabs.isEmpty)

        model.dismissNotice()
        await model.openSpotlightItem("something-else")
        XCTAssertNil(model.notice)
        XCTAssertEqual(counter.count, 1, "a foreign identifier does not even bring the app forward")
    }

    /// The model's switch stores the preference and runs the feed; changes
    /// to mail (a refresh after an action or a sync) run it too.
    func testModelSwitchAndRefreshesDriveTheFeed() async {
        let index: FakeSystemSearchIndex = FakeSystemSearchIndex()
        let (service, model, _) = await makeModel(index: index)
        service.setSystemSearch(ids: [4, 1])

        await model.refreshLive()
        await model.spotlight.waitUntilIdle()
        var ids: [UInt64] = await index.ids
        XCTAssertEqual(ids, [1, 4])

        model.setShowsMailInSpotlight(false)
        await model.spotlight.waitUntilIdle()
        ids = await index.ids
        XCTAssertEqual(ids, [])
        XCTAssertFalse(model.general.showsMailInSpotlight)

        model.setShowsMailInSpotlight(true)
        await model.spotlight.waitUntilIdle()
        ids = await index.ids
        XCTAssertEqual(ids, [1, 4])
    }

    /// "Search encrypted mail" changes what is stored of a message: the
    /// feed runs right after it, so Spotlight does not wait for the next
    /// sync to forget what was inside.
    func testTheSearchChoiceForEncryptedMailDrivesTheFeed() async throws {
        for on in [true, false] {
            let index: FakeSystemSearchIndex = FakeSystemSearchIndex()
            let (service, model, _) = await makeModel(index: index)
            service.setSystemSearch(ids: [4, 1])
            await model.refreshLive()
            await model.spotlight.waitUntilIdle()

            service.encryptionStore.setRelistChanges(1)
            service.removeFromSystemSearch([4])
            model.setSearchEncryptedMail(on)
            for _ in 0..<500 {
                if await index.ids == [1] {
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            let ids: [UInt64] = await index.ids
            XCTAssertEqual(ids, [1], "\(on)")
        }
    }

    // MARK: The app delegate

    /// A picked result that arrives before the core is open is kept and
    /// delivered once the app can open it; other activities are not handled.
    func testDelegateKeepsAPickUntilTheAppIsReady() {
        RimuAppDelegate.openSpotlightItem = nil
        let other: NSUserActivity = NSUserActivity(activityType: "app.rimu.other")
        XCTAssertFalse(RimuAppDelegate.handle(other))

        let pick: NSUserActivity = NSUserActivity(activityType: CSSearchableItemActionType)
        pick.userInfo = [CSSearchableItemActivityIdentifier: "message/5"]
        XCTAssertTrue(RimuAppDelegate.handle(pick))

        var opened: [String] = []
        RimuAppDelegate.openSpotlightItem = { opened.append($0) }
        XCTAssertEqual(opened, ["message/5"])

        pick.userInfo = [CSSearchableItemActivityIdentifier: "message/6"]
        XCTAssertTrue(RimuAppDelegate.handle(pick))
        XCTAssertEqual(opened, ["message/5", "message/6"])
        RimuAppDelegate.openSpotlightItem = nil
    }
}

/// Counts app activations.
@MainActor
final class ActivationCounter {
    /// How often the app was brought forward.
    var count: Int = 0
}

/// Hands out `token-1`, `token-2`, ... from any thread.
final class TokenSource: @unchecked Sendable {
    /// Guards the counter.
    private let lock: NSLock = NSLock()
    /// The last number handed out.
    private var last: Int = 0

    /// The next token.
    ///
    /// - Returns: `token-<n>`.
    func next() -> String {
        lock.lock()
        defer { lock.unlock() }
        last += 1
        return "token-\(last)"
    }
}
